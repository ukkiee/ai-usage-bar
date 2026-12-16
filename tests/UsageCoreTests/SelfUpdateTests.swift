import CryptoKit
import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The checks answer Result<Void, _>, which is not Equatable on its own.
private func same<F: Equatable>(_ a: Result<Void, F>, _ b: Result<Void, F>) -> Bool {
    switch (a, b) {
    case (.success, .success): true
    case (.failure(let x), .failure(let y)): x == y
    default: false
    }
}

/// Install and Relaunch's rules: which release files are taken, how a
/// download is checked, which bundle may replace the app, where it may be
/// installed, and what the next launch makes of it.
@Suite struct SelfUpdateTests {
    private let tag = "v1.3.0"
    private let base = "https://github.com/ukkiee/ai-usage-bar/releases/download/v1.3.0/"
    private let diskImage = Data("disk image bytes".utf8)
    private let crypto = CryptoKitReleaseCrypto()

    static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func digest(_ data: Data) -> String {
        "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func asset(_ name: String, _ data: Data, url: String? = nil, size: Int? = nil, digest: String?? = nil) -> ReleaseAsset {
        ReleaseAsset(name: name, size: size ?? data.count, digest: digest ?? self.digest(data), url: url ?? base + name)
    }

    private func signatureFile(_ key: Curve25519.Signing.PrivateKey, over data: Data) throws -> Data {
        Data((try key.signature(for: data).base64EncodedString() + "\n").utf8)
    }

    private func package(signature: Data) throws -> UpdatePackage {
        try UpdatePackage.select([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage), asset("AI-Usage-Bar-v1.3.0.dmg.sig", signature)], tag: tag).get()
    }

    // MARK: Choosing the files

    @Test func theDiskImageAndItsSignatureOfTheTagAreTakenAndKeptAlike() throws {
        let chosen = try package(signature: Data("sig".utf8))
        #expect(chosen.diskImage.url.absoluteString == base + "AI-Usage-Bar-v1.3.0.dmg")
        #expect(chosen.diskImage.sha256 == Data(SHA256.hash(data: diskImage)))
        #expect(chosen.signature.url.absoluteString == base + "AI-Usage-Bar-v1.3.0.dmg.sig")
        #expect(try UpdatePackage.select(chosen.assets, tag: tag).get() == chosen)
    }

    @Test func anyMissingOrOddFileLeavesOnlyTheReleasePage() {
        let sig = Data("sig".utf8)
        let disk = asset("AI-Usage-Bar-v1.3.0.dmg", diskImage)
        let signature = asset("AI-Usage-Bar-v1.3.0.dmg.sig", sig)
        let cases: [([ReleaseAsset], UpdatePackageRefusal)] = [
            ([asset("AI-Usage-Bar-v1.2.0.dmg", diskImage), signature], .missing(.diskImage)),
            ([asset("AI-Usage-Bar-1.3.0.dmg", diskImage), signature], .missing(.diskImage)),
            ([disk], .missing(.signature)),
            ([disk, disk, signature], .duplicate(.diskImage)),
            ([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage, digest: .some(nil)), signature], .noDigest(.diskImage)),
            ([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage, digest: "md5:abc"), signature], .noDigest(.diskImage)),
            ([disk, asset("AI-Usage-Bar-v1.3.0.dmg.sig", sig, digest: "sha256:" + String(repeating: "g", count: 64))], .noDigest(.signature)),
            ([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage, size: 0), signature], .noSize(.diskImage)),
            ([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage, size: UpdateFileRole.diskImage.byteLimit + 1), signature], .tooLarge(.diskImage)),
            ([disk, asset("AI-Usage-Bar-v1.3.0.dmg.sig", sig, size: UpdateFileRole.signature.byteLimit + 1)], .tooLarge(.signature)),
            ([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage, url: "http://github.com/ukkiee/ai-usage-bar/releases/download/v1.3.0/AI-Usage-Bar-v1.3.0.dmg"),
              signature], .addressNotAllowed(.diskImage)),
            ([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage, url: "https://example.com/ukkiee/ai-usage-bar/releases/download/v1.3.0/AI-Usage-Bar-v1.3.0.dmg"),
              signature], .addressNotAllowed(.diskImage)),
            ([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage, url: "https://github.com/someone/ai-usage-bar/releases/download/v1.3.0/AI-Usage-Bar-v1.3.0.dmg"),
              signature], .addressNotAllowed(.diskImage)),
            // Another release's file under this release's name.
            ([asset("AI-Usage-Bar-v1.3.0.dmg", diskImage, url: "https://github.com/ukkiee/ai-usage-bar/releases/download/v1.2.0/AI-Usage-Bar-v1.3.0.dmg"),
              signature], .addressNotAllowed(.diskImage)),
            ([disk, asset("AI-Usage-Bar-v1.3.0.dmg.sig", sig, url: base + "AI-Usage-Bar-v1.3.0.dmg.sig?x=1")], .addressNotAllowed(.signature)),
            ([disk, asset("AI-Usage-Bar-v1.3.0.dmg.sig", sig, url: "https://github.com/ukkiee/ai-usage-bar/releases/download/%2e%2e/AI-Usage-Bar-v1.3.0.dmg.sig")],
             .addressNotAllowed(.signature)),
        ]
        for (assets, refusal) in cases {
            #expect(UpdatePackage.select(assets, tag: tag) == .failure(refusal), "\(refusal)")
        }
    }

    @Test func anOddAssetListCostsOnlyTheInstallButton() throws {
        let body = try JSONSerialization.data(withJSONObject: ["tag_name": tag, "html_url": "https://github.com/ukkiee/ai-usage-bar/releases/tag/v1.3.0",
                                                              "assets": [["name": 3]]])
        guard case .newer(let release) = UpdateCheck.outcome(of: .success(ReleaseReply(status: 200, body: body)), current: ReleaseVersion(tag: "1.2.0")!) else {
            Issue.record("an odd asset list lost the notice")
            return
        }
        #expect(release.package == nil)
    }

    @Test func downloadsFollowRedirectsOnlyToGitHubsReleaseHostsOverHTTPS() {
        #expect(UpdatePackage.followsRedirect(to: URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1/2?sig=x")))
        #expect(UpdatePackage.followsRedirect(to: URL(string: "https://objects.githubusercontent.com/a")))
        for refused in ["http://release-assets.githubusercontent.com/a", "https://release-assets.githubusercontent.com.example.com/a",
                        "https://user@objects.githubusercontent.com/a", "https://objects.githubusercontent.com:8443/a"] {
            #expect(!UpdatePackage.followsRedirect(to: URL(string: refused)), "\(refused)")
        }
    }

    // MARK: Checking the download

    @Test func onlyTheListedBytesSignedByTheAppsKeyPass() throws {
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation
        let good = try signatureFile(key, over: diskImage)
        let chosen = try package(signature: good)
        func check(_ image: Data, _ signature: Data, _ package: UpdatePackage, key: Data? = nil) -> Result<Void, UpdateVerifyFailure> {
            UpdateVerify.check(diskImage: image, signatureFile: signature, package: package, crypto: crypto, publicKey: key ?? publicKey)
        }
        #expect(same(check(diskImage, good, chosen), .success(())))
        #expect(same(check(diskImage + Data([0]), good, chosen), .failure(.size(.diskImage))))
        var flipped = diskImage
        flipped[0] ^= 1
        #expect(same(check(flipped, good, chosen), .failure(.digest(.diskImage))))

        // The listed digests match, but another key signed: the digest says nothing of who made it.
        let forged = try signatureFile(Curve25519.Signing.PrivateKey(), over: diskImage)
        #expect(same(check(diskImage, forged, try package(signature: forged)), .failure(.signatureInvalid)))
        let other = try signatureFile(key, over: Data("other".utf8))
        #expect(same(check(diskImage, other, try package(signature: other)), .failure(.signatureInvalid)))
        #expect(same(check(diskImage, good, chosen, key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation), .failure(.signatureInvalid)))

        for unreadable in [Data("not base64!".utf8), Data(Data(count: 32).base64EncodedString().utf8),
                           Data((try key.signature(for: diskImage).base64EncodedString() + "\nmore").utf8)] {
            #expect(same(check(diskImage, unreadable, try package(signature: unreadable)), .failure(.signatureUnreadable)))
        }
    }

    @Test func theAppsKeyIsAnEd25519KeyAndTheSigningScriptReadsTheSameLine() throws {
        #expect(try Curve25519.Signing.PublicKey(rawRepresentation: UpdateTrust.publicKey).rawRepresentation.base64EncodedString() == UpdateTrust.publicKeyBase64)
        let script = try String(contentsOf: Self.root.appendingPathComponent("scripts/release-sign.swift"), encoding: .utf8)
        let named = try #require(script.components(separatedBy: "\n").first { $0.hasPrefix("let keySource = ") })
        let source = String(named.dropFirst("let keySource = ".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let text = try String(contentsOf: Self.root.appendingPathComponent(source), encoding: .utf8)
        let lines = text.components(separatedBy: "\n").filter { $0.contains("publicKeyBase64 = ") }
        #expect(lines == ["    public static let publicKeyBase64 = \"\(UpdateTrust.publicKeyBase64)\""])
    }

    // MARK: The bundle in the disk image

    private func plist(id: String? = UpdateBundle.bundleID, version: String? = "1.3.0") throws -> Data {
        var info: [String: Any] = [:]
        if let id { info["CFBundleIdentifier"] = id }
        if let version { info["CFBundleShortVersionString"] = version }
        return try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    }

    @Test func onlyThisAppAtTheTaggedNewerVersionIsInstalled() throws {
        let expected = ReleaseVersion(tag: tag)!
        let current = ReleaseVersion(tag: "1.2.0")!
        #expect(same(UpdateBundle.check(infoPlist: try plist(), expected: expected, current: current), .success(())))
        #expect(same(UpdateBundle.check(infoPlist: try plist(id: "com.example.other"), expected: expected, current: current), .failure(.bundleID("com.example.other"))))
        #expect(same(UpdateBundle.check(infoPlist: try plist(id: nil), expected: expected, current: current), .failure(.bundleID(nil))))
        #expect(same(UpdateBundle.check(infoPlist: try plist(version: "1.3.1"), expected: expected, current: current), .failure(.version("1.3.1"))))
        #expect(same(UpdateBundle.check(infoPlist: try plist(version: "1.1.0"), expected: ReleaseVersion(tag: "1.1.0")!, current: current),
                     .failure(.notNewer(ReleaseVersion(tag: "1.1.0")!))))
        #expect(same(UpdateBundle.check(infoPlist: Data("{".utf8), expected: expected, current: current), .failure(.unreadable)))
    }

    /// scripts/bundle.sh names the bundle and its id, and scripts/release.sh
    /// names the disk image; the install looks for what they make.
    @Test func theNamesAreTheOnesTheBuildAndReleaseMake() throws {
        let bundle = try String(contentsOf: Self.root.appendingPathComponent("scripts/bundle.sh"), encoding: .utf8).components(separatedBy: "\n")
        #expect(bundle.contains("name=\"\(UpdateBundle.name.replacingOccurrences(of: ".app", with: ""))\""))
        #expect(bundle.contains("bundle_id=\"\(UpdateBundle.bundleID)\""))
        let release = try String(contentsOf: Self.root.appendingPathComponent("scripts/release.sh"), encoding: .utf8).components(separatedBy: "\n")
        let named = "dmg_name=\"" + UpdatePackage.diskImageName(tag: "$tag") + "\""
        #expect(release.filter { $0.hasPrefix("dmg_name=") } == [named], "scripts/release.sh no longer makes \(named)")
        #expect(release.contains("tag=\"v$version\""), "scripts/release.sh no longer tags v<version>")
        for readme in ["README.md", "README.ko.md"] {
            let text = try String(contentsOf: Self.root.appendingPathComponent(readme), encoding: .utf8)
            #expect(text.contains(ReleaseSource.releasesPage.absoluteString + "/latest"), "\(readme)")
        }
    }

    // MARK: Where the app runs

    @Test func anAppThatCannotBeRenamedInPlaceIsNotInstalledOver() {
        let app = "/Applications/AI Usage Bar.app"
        #expect(same(UpdatePlace.check(bundlePath: app, isWritable: { _ in true }), .success(())))
        #expect(same(UpdatePlace.check(bundlePath: "/private/var/folders/x/T/AppTranslocation/ABC/d/AI Usage Bar.app", isWritable: { _ in true }),
                     .failure(.translocated)))
        #expect(same(UpdatePlace.check(bundlePath: app, isWritable: { $0 != "/Applications" }), .failure(.folderNotWritable)))
        #expect(same(UpdatePlace.check(bundlePath: app, isWritable: { $0 != app }), .failure(.appNotWritable)))
        #expect(same(UpdatePlace.check(bundlePath: "/private/tmp/ai-usage-bar/.build/debug", isWritable: { _ in true }), .failure(.notAnApp)))
    }

    // MARK: The next launch

    @Test func theNextLaunchTellsWhetherTheSwapHappened() {
        let version = ReleaseVersion(tag: tag)!
        #expect(UpdateAftermath.after(installing: version, current: ReleaseVersion(tag: "1.3")!) == .installed(version))
        #expect(UpdateAftermath.after(installing: version, current: ReleaseVersion(tag: "1.2.0")!) == .notInstalled(version))
        #expect(UpdateAftermath.after(installing: version, current: nil) == .notInstalled(version))
        #expect(UpdateAftermath.after(installing: nil, current: ReleaseVersion(tag: "1.2.0")!) == .none)
    }

    @Test func aLoginOrARemovalHoldsTheInstallBack() {
        #expect(UpdateBusy.of(loginRunning: true, removalRunning: true) == .login)
        #expect(UpdateBusy.of(loginRunning: false, removalRunning: true) == .removal)
        #expect(UpdateBusy.of(loginRunning: false, removalRunning: false) == nil)
    }
}
