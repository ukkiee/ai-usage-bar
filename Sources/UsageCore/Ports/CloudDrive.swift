import Foundation

/// iCloud Drive, which only Mac Totals reaches (ADR 0005). Any call may wait on
/// macOS's permission prompt or on iCloud itself, so callers keep these calls
/// off the engine's job and off the cooperative threads.
public protocol CloudDrive: Sendable {
    /// iCloud Drive's own folder, `~/Library/Mobile Documents/com~apple~CloudDocs`.
    /// macOS makes it when iCloud Drive is on; the app never does.
    var root: String { get }
    /// What is at `path`, without reading it; nil when nothing is.
    func item(atPath path: String) throws(CloudDriveError) -> CloudItem?
    func fileNames(inFolder path: String) throws(CloudDriveError) -> [String]
    /// The file's bytes, never waiting for a download: a file iCloud keeps in
    /// the cloud only fails with `.notDownloaded`, one over `maxBytes` with `.tooLarge`.
    func contents(atPath path: String, maxBytes: Int) throws(CloudDriveError) -> Data
    /// Through a temporary file and a rename, so a reader never sees half a file.
    func writeAtomically(_ data: Data, toPath path: String) throws(CloudDriveError)
    /// A file already gone counts as removed.
    func removeFile(atPath path: String) throws(CloudDriveError)
    /// One folder inside a folder that is there; one already there counts as made.
    func createFolder(atPath path: String) throws(CloudDriveError)
    /// Asks iCloud to download a file it keeps in the cloud only, and returns at once.
    func requestDownload(atPath path: String) throws(CloudDriveError)
}

public struct CloudItem: Equatable, Sendable {
    public var isFolder: Bool
    /// iCloud keeps the file in the cloud only ("Optimize Mac Storage"):
    /// reading it would wait for the download.
    public var isDataless: Bool
    public var modifiedAt: Date

    public init(isFolder: Bool, isDataless: Bool = false, modifiedAt: Date) {
        self.isFolder = isFolder
        self.isDataless = isDataless
        self.modifiedAt = modifiedAt
    }
}

public enum CloudDriveError: Error, Equatable, Sendable {
    /// Nothing at the path, or a folder on the way is missing.
    case absent
    /// macOS refused: iCloud Drive is not allowed for this app in its privacy settings.
    case denied
    /// iCloud keeps the file in the cloud only.
    case notDownloaded
    case tooLarge
    case failed(String)
}

/// Where Mac Totals can never work (tests that do not ask for it): every call fails.
public struct NoCloudDrive: CloudDrive {
    public init() {}
    public var root: String { "/nonexistent/iCloud Drive" }
    public func item(atPath path: String) throws(CloudDriveError) -> CloudItem? { throw .failed("no iCloud Drive here") }
    public func fileNames(inFolder path: String) throws(CloudDriveError) -> [String] { throw .failed("no iCloud Drive here") }
    public func contents(atPath path: String, maxBytes: Int) throws(CloudDriveError) -> Data { throw .failed("no iCloud Drive here") }
    public func writeAtomically(_ data: Data, toPath path: String) throws(CloudDriveError) { throw .failed("no iCloud Drive here") }
    public func removeFile(atPath path: String) throws(CloudDriveError) { throw .failed("no iCloud Drive here") }
    public func createFolder(atPath path: String) throws(CloudDriveError) { throw .failed("no iCloud Drive here") }
    public func requestDownload(atPath path: String) throws(CloudDriveError) { throw .failed("no iCloud Drive here") }
}

/// Which Mac this is, for its Mac Ledger.
public protocol ThisMac: Sendable {
    /// The hardware UUID; nil when it cannot be read.
    func hardwareUUID() -> String?
    /// The computer name from Sharing settings; nil when it cannot be read.
    func computerName() -> String?
    /// nil when it cannot be told.
    func kind() -> MacKind?
    /// The app's version ("0.3.0"); nil for a build without one.
    func appVersion() -> String?
}

public struct UnknownMac: ThisMac {
    public init() {}
    public func hardwareUUID() -> String? { nil }
    public func computerName() -> String? { nil }
    public func kind() -> MacKind? { nil }
    public func appVersion() -> String? { nil }
}
