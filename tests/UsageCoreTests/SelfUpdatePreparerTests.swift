import CryptoKit
import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The preparation over a fake network and fake hdiutil, codesign and ditto,
/// on real folders: whatever happens, the download folder goes, a mounted
/// image is detached, and the installed app is never touched.
@Suite struct SelfUpdatePreparerTests {
    private let tag = "v1.3.0"
    private let image = Data("disk image".utf8)
    private let key = Curve25519.Signing.PrivateKey()

    private var release: LatestRelease {
        LatestRelease(version: ReleaseVersion(tag: tag)!, tag: tag, page: ReleaseSource.releasesPage)
    }

    private func package(signature: Data) throws -> UpdatePackage {
        func digest(_ data: Data) -> String { "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let base = "https://github.com/ukkiee/ai-usage-bar/releases/download/v1.3.0/"
        return try UpdatePackage.select([
            ReleaseAsset(name: "AI-Usage-Bar-v1.3.0.dmg", size: image.count, digest: digest(image), url: base + "AI-Usage-Bar-v1.3.0.dmg"),
            ReleaseAsset(name: "AI-Usage-Bar-v1.3.0.dmg.sig", size: signature.count, digest: digest(signature), url: base + "AI-Usage-Bar-v1.3.0.dmg.sig"),
        ], tag: tag).get()
    }

    private struct Rig {
        let preparer: SelfUpdatePreparer
        let package: UpdatePackage
        let files: FolderFiles
        let commands: FakeImageTools
        let downloads: ServedFiles
    }

    private func rig(signedBy signer: Curve25519.Signing.PrivateKey, attachExit: Int32 = 0, mountedVersion: String? = "1.3.0") throws -> Rig {
        let signature = Data(try signer.signature(for: image).base64EncodedString().utf8)
        let package = try package(signature: signature)
        let files = try FolderFiles()
        let commands = FakeImageTools(attachExit: attachExit, mountedVersion: mountedVersion)
        let downloads = ServedFiles(bodies: [package.diskImage.url: image, package.signature.url: signature])
        let ports = UpdatePorts(feed: NoUpdates(), downloader: downloads, files: files, crypto: CryptoKitReleaseCrypto(), launcher: NoUpdates())
        let preparer = SelfUpdatePreparer(ports: ports, processes: commands, current: ReleaseVersion(tag: "1.2.0")!, publicKey: key.publicKey.rawRepresentation)
        return Rig(preparer: preparer, package: package, files: files, commands: commands, downloads: downloads)
    }

    @Test func aSignedImageIsStagedBesideTheAppAndEverythingElseCleared() async throws {
        let rig = try rig(signedBy: key)
        defer { rig.files.removeAll() }
        let stages = Box<[UpdateStage]>()
        let result = await rig.preparer.prepare(release, package: rig.package, bundlePath: rig.files.app) { stage in
            stages.set((stages.value ?? []) + [stage])
        }
        let update = try result.get()
        #expect(stages.value == [.downloading, .verifying, .preparing])
        #expect((update.stage as NSString).deletingLastPathComponent == (rig.files.app as NSString).deletingLastPathComponent)
        #expect(((update.stage as NSString).lastPathComponent).hasPrefix(SelfUpdatePreparer.stagePrefix))
        #expect(FileManager.default.fileExists(atPath: update.newBundle + "/Contents/Info.plist"))
        #expect(rig.commands.tools == ["hdiutil attach", "codesign --verify", "ditto", "hdiutil detach"])
        #expect(rig.files.leftInTemporary.isEmpty)
        #expect(try String(contentsOfFile: rig.files.app + "/version", encoding: .utf8) == "installed")
    }

    @Test func aForgedDownloadIsNeverMounted() async throws {
        let rig = try rig(signedBy: Curve25519.Signing.PrivateKey())
        defer { rig.files.removeAll() }
        let result = await rig.preparer.prepare(release, package: rig.package, bundlePath: rig.files.app) { _ in }
        #expect(result == .failure(.verify(.signatureInvalid)))
        #expect(rig.commands.tools.isEmpty)
        #expect(rig.files.leftInTemporary.isEmpty)
    }

    @Test func anImageHoldingAnotherVersionIsDetachedAndNothingStaged() async throws {
        let rig = try rig(signedBy: key, mountedVersion: "1.3.1")
        defer { rig.files.removeAll() }
        let result = await rig.preparer.prepare(release, package: rig.package, bundlePath: rig.files.app) { _ in }
        #expect(result == .failure(.bundle(.version("1.3.1"))))
        #expect(rig.commands.tools == ["hdiutil attach", "hdiutil detach"])
        #expect(rig.files.leftInTemporary.isEmpty)
        #expect(rig.files.besideApp == ["AI Usage Bar.app"])
    }

    @Test func aFailedMountIsReportedAndCleanedUp() async throws {
        let rig = try rig(signedBy: key, attachExit: 1)
        defer { rig.files.removeAll() }
        let result = await rig.preparer.prepare(release, package: rig.package, bundlePath: rig.files.app) { _ in }
        guard case .failure(.mount) = result else { Issue.record("\(result)"); return }
        #expect(rig.commands.tools == ["hdiutil attach"])
        #expect(rig.files.leftInTemporary.isEmpty)
    }

    @Test func aTranslocatedAppDownloadsNothing() async throws {
        let rig = try rig(signedBy: key)
        defer { rig.files.removeAll() }
        let result = await rig.preparer.prepare(release, package: rig.package, bundlePath: "/private/var/folders/x/T/AppTranslocation/A/d/AI Usage Bar.app") { _ in }
        #expect(result == .failure(.place(.translocated)))
        #expect(rig.downloads.requested.isEmpty)
    }
}

/// Real files under one temporary folder: an installed app and a temporary directory.
private final class FolderFiles: UpdateFiles, @unchecked Sendable {
    let root: String
    let app: String
    let temporaryDirectory: String
    private let local = LocalUpdateFiles()

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SelfUpdatePreparerTests-\(UUID().uuidString)").path
        app = root + "/Applications/AI Usage Bar.app"
        temporaryDirectory = root + "/tmp"
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        try Data("installed".utf8).write(to: URL(fileURLWithPath: app + "/version"))
        try FileManager.default.createDirectory(atPath: temporaryDirectory, withIntermediateDirectories: true)
    }

    var leftInTemporary: [String] { (try? FileManager.default.contentsOfDirectory(atPath: temporaryDirectory)) ?? ["unreadable"] }
    var besideApp: [String] { (try? FileManager.default.contentsOfDirectory(atPath: root + "/Applications")) ?? ["unreadable"] }
    func removeAll() { try? FileManager.default.removeItem(atPath: root) }

    func makeUniqueFolder(in parent: String, prefix: String) throws(UpdateFilesFailure) -> String { try local.makeUniqueFolder(in: parent, prefix: prefix) }
    func makeFolder(_ path: String) throws(UpdateFilesFailure) { try local.makeFolder(path) }
    func read(_ path: String, limit: Int) throws(UpdateFilesFailure) -> Data { try local.read(path, limit: limit) }
    func exists(_ path: String) -> Bool { local.exists(path) }
    func isWritable(_ path: String) -> Bool { local.isWritable(path) }
    func remove(_ path: String) { local.remove(path) }
}

private final class ServedFiles: UpdateDownloader, @unchecked Sendable {
    let bodies: [URL: Data]
    private let lock = NSLock()
    private var asked: [URL] = []

    init(bodies: [URL: Data]) {
        self.bodies = bodies
    }

    var requested: [URL] { lock.withLock { asked } }

    func download(_ file: UpdateFile, to destination: String) async -> Result<Void, UpdateDownloadFailure> {
        lock.withLock { asked.append(file.url) }
        guard let body = bodies[file.url] else { return .failure(.status(404)) }
        return FileManager.default.createFile(atPath: destination, contents: body) ? .success(()) : .failure(.file(destination))
    }
}

/// hdiutil attach "mounts" an app of `mountedVersion` by writing it into the
/// mount point, or answers `attachExit`; ditto copies; the rest succeed.
private final class FakeImageTools: ProcessRunner, @unchecked Sendable {
    let attachExit: Int32
    let mountedVersion: String?
    private let lock = NSLock()
    private var recorded: [String] = []

    init(attachExit: Int32, mountedVersion: String?) {
        self.attachExit = attachExit
        self.mountedVersion = mountedVersion
    }

    /// Each run as its tool and first argument.
    var tools: [String] { lock.withLock { recorded } }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let tool = (request.executable as NSString).lastPathComponent
        let first = request.arguments.first ?? ""
        lock.withLock { recorded.append(tool == "ditto" ? tool : tool + " " + first) }
        switch (tool, first) {
        case ("hdiutil", "attach"):
            guard attachExit == 0 else { return ProcessResult(exitCode: attachExit, stdout: Data("attach failed".utf8)) }
            if let mountedVersion, let at = request.arguments.firstIndex(of: "-mountpoint") {
                let contents = request.arguments[at + 1] + "/" + UpdateBundle.name + "/Contents"
                try FileManager.default.createDirectory(atPath: contents, withIntermediateDirectories: true)
                let info: [String: Any] = ["CFBundleIdentifier": UpdateBundle.bundleID, "CFBundleShortVersionString": mountedVersion]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: URL(fileURLWithPath: contents + "/Info.plist"))
            }
        case ("ditto", _):
            try FileManager.default.copyItem(atPath: request.arguments[0], toPath: request.arguments[1])
        default:
            break
        }
        return ProcessResult(exitCode: 0, stdout: Data())
    }
}
