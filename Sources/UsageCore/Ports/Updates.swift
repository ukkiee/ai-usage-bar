import Foundation

// MARK: - The release check

/// Every header the release check sends; the adapter adds none of its own choosing.
public struct ReleaseRequestHeader: Equatable, Sendable {
    public let name: String
    public let value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

/// The one request the release check makes, decided in `UpdateCheck.request(appVersion:)`.
public struct ReleaseRequest: Equatable, Sendable {
    /// Always a GET with no body.
    public let url: URL
    public let headers: [ReleaseRequestHeader]
    /// A longer body is dropped unread.
    public let byteLimit: Int
    /// For the whole exchange, redirects included.
    public let timeout: Duration

    public init(url: URL, headers: [ReleaseRequestHeader], byteLimit: Int, timeout: Duration) {
        self.url = url
        self.headers = headers
        self.byteLimit = byteLimit
        self.timeout = timeout
    }
}

/// A reply as the check reads it. Header names are lowercased, so a lookup
/// does not depend on how the server spelled them.
public struct ReleaseReply: Equatable, Sendable {
    public let status: Int
    public let body: Data
    public let headers: [String: String]

    public init(status: Int, body: Data, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

/// Why no reply came back to read.
public enum ReleaseFetchFailure: Error, Equatable, Sendable {
    /// Offline, timed out, TLS, a refused connection.
    case transport(String)
    /// The body passed `ReleaseRequest.byteLimit`.
    case tooLarge
}

/// Reaches GitHub for the latest release. Sends exactly `request` once: no
/// cookies, credentials or cache, redirects only where
/// `UpdateCheck.followsRedirect(to:)` allows. A refused redirect comes back
/// as its own 3xx reply.
public protocol ReleaseFeed: Sendable {
    func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure>
}

// MARK: - Install and Relaunch

/// Why a file of the update did not arrive whole.
public enum UpdateDownloadFailure: Error, Equatable, Sendable {
    /// Offline, timed out, TLS.
    case transport(String)
    /// Any final answer but 200, a refused redirect's 3xx included.
    case status(Int)
    /// More bytes than `UpdateFileRole.byteLimit`.
    case tooLarge
    /// The bytes came but could not be written.
    case file(String)
}

/// Fetches one file of an update, only when the user asked to install it.
/// The same session rules as `ReleaseFeed`; redirects only where
/// `UpdatePackage.followsRedirect(to:)` allows.
public protocol UpdateDownloader: Sendable {
    /// Writes the body to `destination`, which must not exist yet. Stops at
    /// `file.role.byteLimit` bytes and after `file.role.timeout`.
    func download(_ file: UpdateFile, to destination: String) async -> Result<Void, UpdateDownloadFailure>
}

public struct UpdateFilesFailure: Error, Equatable, Sendable {
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

/// The file operations an install needs beyond `FileSystem`.
public protocol UpdateFiles: Sendable {
    /// The user's temporary folder, where downloads and the mount point go.
    var temporaryDirectory: String { get }
    /// A new, empty folder with a unique name in `parent`, readable by this user only.
    func makeUniqueFolder(in parent: String, prefix: String) throws(UpdateFilesFailure) -> String
    func makeFolder(_ path: String) throws(UpdateFilesFailure)
    /// The whole file; files over `limit` bytes are refused unread.
    func read(_ path: String, limit: Int) throws(UpdateFilesFailure) -> Data
    func exists(_ path: String) -> Bool
    /// access(2) W_OK as this process, asked at the moment it is needed.
    func isWritable(_ path: String) -> Bool
    /// Best effort: whatever is left is in a folder no one else reads.
    func remove(_ path: String)
}

/// The two checks an update's bytes go through. Kept behind a port so the
/// rules that decide on them stay in UsageCore with the rest.
public protocol ReleaseCrypto: Sendable {
    func sha256(_ data: Data) -> Data
    /// Ed25519 over `data`, with `publicKey` as its raw 32 bytes. False for a
    /// key or signature that does not read.
    func isValidSignature(_ signature: Data, of data: Data, publicKey: Data) -> Bool
}

public struct DetachedLaunchFailure: Error, Equatable, Sendable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }
}

/// Starts a program that outlives this app: in a session of its own, holding
/// none of the app's open files.
public protocol DetachedLauncher: Sendable {
    /// The new process's id.
    func launch(_ executable: String, _ arguments: [String]) -> Result<Int32, DetachedLaunchFailure>
}

/// What the update check and Install and Relaunch reach the machine through,
/// beside `Environment`'s processes, files and clock.
public struct UpdatePorts: Sendable {
    public var feed: any ReleaseFeed
    public var downloader: any UpdateDownloader
    public var files: any UpdateFiles
    public var crypto: any ReleaseCrypto
    public var launcher: any DetachedLauncher

    public init(feed: any ReleaseFeed, downloader: any UpdateDownloader, files: any UpdateFiles, crypto: any ReleaseCrypto, launcher: any DetachedLauncher) {
        self.feed = feed
        self.downloader = downloader
        self.files = files
        self.crypto = crypto
        self.launcher = launcher
    }

    /// For environments that never check or install: every call fails.
    public static var none: UpdatePorts {
        UpdatePorts(feed: NoUpdates(), downloader: NoUpdates(), files: NoUpdates(), crypto: NoUpdates(), launcher: NoUpdates())
    }
}

/// Fails everything it is asked, and verifies nothing.
public struct NoUpdates: ReleaseFeed, UpdateDownloader, UpdateFiles, ReleaseCrypto, DetachedLauncher {
    public init() {}
    private static let reason = "no updates in this environment"
    public func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure> { .failure(.transport(Self.reason)) }
    public func download(_ file: UpdateFile, to destination: String) async -> Result<Void, UpdateDownloadFailure> { .failure(.transport(Self.reason)) }
    public var temporaryDirectory: String { "/nonexistent" }
    public func makeUniqueFolder(in parent: String, prefix: String) throws(UpdateFilesFailure) -> String { throw UpdateFilesFailure(path: parent, reason: Self.reason) }
    public func makeFolder(_ path: String) throws(UpdateFilesFailure) { throw UpdateFilesFailure(path: path, reason: Self.reason) }
    public func read(_ path: String, limit: Int) throws(UpdateFilesFailure) -> Data { throw UpdateFilesFailure(path: path, reason: Self.reason) }
    public func exists(_ path: String) -> Bool { false }
    public func isWritable(_ path: String) -> Bool { false }
    public func remove(_ path: String) {}
    public func sha256(_ data: Data) -> Data { Data() }
    public func isValidSignature(_ signature: Data, of data: Data, publicKey: Data) -> Bool { false }
    public func launch(_ executable: String, _ arguments: [String]) -> Result<Int32, DetachedLaunchFailure> { .failure(DetachedLaunchFailure(reason: Self.reason)) }
}
