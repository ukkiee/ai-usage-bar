import Foundation
import Testing
@testable import UsageCore

/// iCloud Drive in memory: files by path, each local or dataless, with every
/// call recorded, so a test can tell whether the app touched it at all.
final class FakeCloudDrive: CloudDrive, @unchecked Sendable {
    let root: String
    private let clock: FakeClock
    private let lock = NSLock()
    private var files: [String: (data: Data, isDataless: Bool, modifiedAt: Date)] = [:]
    private var folders: Set<String>
    private var refusing = false
    private var failingWrites = false
    private var recorded: [String] = []
    private var downloads: [String] = []
    private var hook: (@Sendable (String) -> Void)?

    init(root: String, clock: FakeClock) {
        self.root = root
        self.clock = clock
        folders = [root]
    }

    var folder: String { MacTotalsKeeper.folder(self) }

    /// Every call, as "<call> <path>".
    var calls: [String] { lock.withLock { recorded } }
    var downloadRequests: [String] { lock.withLock { downloads } }

    /// iCloud Drive off on this Mac: no root folder.
    func turnOffDrive() { lock.withLock { _ = folders.remove(root) } }
    /// macOS refuses every call, as after the user denied access.
    func refuseAccess() { lock.withLock { refusing = true } }
    func failWrites() { lock.withLock { failingWrites = true } }
    /// Runs as each call starts, before it does anything.
    func onCall(_ hook: @escaping @Sendable (String) -> Void) { lock.withLock { self.hook = hook } }

    func file(_ name: String) -> Data? { lock.withLock { files[folder + "/" + name]?.data } }
    func file(atPath path: String) -> Data? { lock.withLock { files[path]?.data } }

    /// A file anywhere under the root, its folders made as needed, as iCloud
    /// brings another Mac's file.
    func put(_ data: Data, atPath path: String, isDataless: Bool = false, modifiedAt: Date? = nil) {
        lock.withLock {
            var parent = (path as NSString).deletingLastPathComponent
            while parent.hasPrefix(root + "/") {
                folders.insert(parent)
                parent = (parent as NSString).deletingLastPathComponent
            }
            files[path] = (data, isDataless, modifiedAt ?? clock.now())
        }
    }
    var fileNames: [String] { lock.withLock { files.keys.map { ($0 as NSString).lastPathComponent }.sorted() } }

    func put(_ data: Data, name: String, isDataless: Bool = false, modifiedAt: Date? = nil) {
        lock.withLock {
            folders.insert(folder)
            files[folder + "/" + name] = (data, isDataless, modifiedAt ?? clock.now())
        }
    }

    /// Another Mac's Mac Ledger under its own id.
    func put(_ ledger: MacLedger, isDataless: Bool = false, modifiedAt: Date? = nil) {
        put(try! MacLedgerCoding.encode(ledger), name: ledger.macID + ".json", isDataless: isDataless, modifiedAt: modifiedAt)
    }

    /// iCloud finished the download.
    func download(_ name: String) {
        lock.withLock { files[folder + "/" + name]?.isDataless = false }
    }

    private func record(_ call: String, _ path: String) throws(CloudDriveError) {
        let (hook, refused) = lock.withLock {
            recorded.append(call + " " + path)
            return (self.hook, refusing)
        }
        hook?(call + " " + path)
        if refused { throw .denied }
    }

    func item(atPath path: String) throws(CloudDriveError) -> CloudItem? {
        try record("item", path)
        return lock.withLock {
            if folders.contains(path) { return CloudItem(isFolder: true, modifiedAt: clock.now()) }
            return files[path].map { CloudItem(isFolder: false, isDataless: $0.isDataless, modifiedAt: $0.modifiedAt) }
        }
    }

    func fileNames(inFolder path: String) throws(CloudDriveError) -> [String] {
        try record("list", path)
        lock.lock()
        defer { lock.unlock() }
        guard folders.contains(path) else { throw .absent }
        return files.keys.filter { ($0 as NSString).deletingLastPathComponent == path }.map { ($0 as NSString).lastPathComponent }.sorted()
    }

    func contents(atPath path: String, maxBytes: Int) throws(CloudDriveError) -> Data {
        try record("read", path)
        lock.lock()
        defer { lock.unlock() }
        guard let file = files[path] else { throw .absent }
        if file.isDataless { throw .notDownloaded }
        if file.data.count > maxBytes { throw .tooLarge }
        return file.data
    }

    func writeAtomically(_ data: Data, toPath path: String) throws(CloudDriveError) {
        try record("write", path)
        lock.lock()
        defer { lock.unlock() }
        if failingWrites { throw .failed("disk full") }
        guard folders.contains((path as NSString).deletingLastPathComponent) else { throw .absent }
        files[path] = (data, false, clock.now())
    }

    func removeFile(atPath path: String) throws(CloudDriveError) {
        try record("remove", path)
        lock.withLock { _ = files.removeValue(forKey: path) }
    }

    func createFolder(atPath path: String) throws(CloudDriveError) {
        try record("mkdir", path)
        lock.lock()
        defer { lock.unlock() }
        guard folders.contains((path as NSString).deletingLastPathComponent) else { throw .absent }
        folders.insert(path)
    }

    func requestDownload(atPath path: String) throws(CloudDriveError) {
        lock.withLock {
            recorded.append("download " + path)
            downloads.append(path)
        }
    }
}

struct FakeMac: ThisMac {
    var uuid: String? = "11111111-2222-3333-4444-555555555555"
    var name: String? = "작업용 MacBook"
    var macKind: MacKind? = .laptop
    var version: String? = "0.3.0"
    func hardwareUUID() -> String? { uuid }
    func computerName() -> String? { name }
    func kind() -> MacKind? { macKind }
    func appVersion() -> String? { version }
}
