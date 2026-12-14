import Foundation

/// Everything UsageCore reaches outside the process through. The app hands in the
/// live implementations (`Environment.live()`); tests hand in fakes, so no test
/// touches the network, the Keychain, a CLI or the user's real home.
public struct Environment: Sendable {
    /// The user's home folder, the parent of `.claude` and friends. Never resolved
    /// through symlinks: the Claude Keychain item name is hashed from the path as written.
    public var homeDirectory: String
    public var clock: any WallClock
    /// The system time zone, asked again on every use rather than kept from
    /// launch: the user can change it while the app runs, and dates follow the
    /// new one from the next refresh (spec 4.5).
    public var timeZone: TimeZone {
        get { timeZoneSource() }
        set {
            let zone = newValue
            timeZoneSource = { zone }
        }
    }
    /// Where `timeZone` comes from. A fixed zone unless set to follow something.
    public var timeZoneSource: @Sendable () -> TimeZone
    public var http: any HTTPTransport
    public var keychain: any KeychainReader
    public var processes: any ProcessRunner
    public var files: any FileSystem
    /// The app's own folder (`~/Library/Application Support/AI Usage Bar`).
    public var stateDirectory: String
    public var log: any LogSink
    /// Starts programs on a pseudo-terminal (Delegated Refresh).
    public var terminals: any TerminalLauncher
    /// The app's own environment variables. A login item gets no shell PATH.
    public var variables: [String: String]
    /// iCloud Drive, touched only while Mac Totals is on (ADR 0005).
    public var cloudDrive: any CloudDrive
    public var thisMac: any ThisMac

    public init(
        homeDirectory: String,
        clock: any WallClock,
        timeZone: TimeZone,
        http: any HTTPTransport,
        keychain: any KeychainReader,
        processes: any ProcessRunner,
        files: any FileSystem,
        stateDirectory: String,
        log: any LogSink,
        terminals: any TerminalLauncher = NoTerminals(),
        variables: [String: String] = [:],
        cloudDrive: any CloudDrive = NoCloudDrive(),
        thisMac: any ThisMac = UnknownMac()
    ) {
        self.homeDirectory = homeDirectory
        self.clock = clock
        self.timeZoneSource = { timeZone }
        self.http = http
        self.keychain = keychain
        self.processes = processes
        self.files = files
        self.stateDirectory = stateDirectory
        self.log = log
        self.terminals = terminals
        self.variables = variables
        self.cloudDrive = cloudDrive
        self.thisMac = thisMac
    }
}

// MARK: - Clock

public protocol WallClock: Sendable {
    func now() -> Date
    /// Waits until `seconds` of this clock's time have passed. A fake clock
    /// returns only when the test advances it.
    func sleep(seconds: Double) async throws
    /// Seconds on a clock that only moves forward, whatever the wall clock is set
    /// to, and keeps counting while the Mac sleeps. It starts over when the Mac
    /// restarts, so it measures time within one boot only.
    func uptime() -> TimeInterval
}

// MARK: - HTTP

public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    /// Total time allowed for the request, not an idle timeout.
    public var timeout: Double

    public init(method: String = "GET", url: URL, headers: [String: String] = [:], body: Data? = nil, timeout: Double) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

public enum HTTPError: Error, Sendable, Equatable {
    case timedOut
    case unreachable(String)
}

public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

// MARK: - Keychain

public enum KeychainRead: Sendable, Equatable {
    case found(String)
    case notFound
    /// The item exists but could not be read in time (an authorization prompt
    /// nobody answers). Not the same as missing.
    case blocked
    case failed(String)
}

/// Read-only by design: there is deliberately no write call (ADR 0001).
public protocol KeychainReader: Sendable {
    func readGenericPassword(service: String) async -> KeychainRead
}

// MARK: - Processes

public struct ProcessRequest: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]
    /// nil inherits the app's environment.
    public var environment: [String: String]?
    public var currentDirectory: String?
    public var timeout: Double

    public init(executable: String, arguments: [String], environment: [String: String]? = nil, currentDirectory: String? = nil, timeout: Double) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
        self.timeout = timeout
    }
}

public struct ProcessResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: Data

    public init(exitCode: Int32, stdout: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
    }
}

public enum ProcessError: Error, Sendable, Equatable {
    case timedOut
    case couldNotStart(String)
}

public protocol ProcessRunner: Sendable {
    func run(_ request: ProcessRequest) async throws -> ProcessResult
}

// MARK: - Files

public protocol FileSystem: Sendable {
    func contents(atPath path: String) throws -> Data
    func fileExists(atPath path: String) -> Bool
    func isDirectory(atPath path: String) -> Bool
    func contentsOfDirectory(atPath path: String) throws -> [String]
    /// The target of a symbolic link, or nil when `path` is not one.
    func symbolicLinkDestination(atPath path: String) -> String?
    /// Whether anything is at `path` itself (a symlink is there wherever it
    /// points). `.absent` only when the file system answers that nothing is
    /// (ENOENT, ENOTDIR); a folder on the way that may not be searched, or any
    /// other failure, is `.unknown`, which callers treat as there but unread.
    func presence(atPath path: String) -> PathPresence
    /// Renames `path` to `destination`, replacing what is there (rename(2)).
    /// A symlink is moved itself, never its target, and needs no read permission.
    func rename(atPath path: String, toPath destination: String) throws
    /// `path` with every symlink resolved (realpath).
    func resolvingSymlinks(inPath path: String) -> String
    func createDirectory(atPath path: String) throws
    /// Writes through a temporary file and a rename, so a reader never sees half a file.
    func writeAtomically(_ data: Data, toPath path: String) throws
    /// As `writeAtomically`, with the new file owner-only (0600) from the start.
    func writeOwnerOnly(_ data: Data, toPath path: String) throws
    /// A file this process may run.
    func isExecutableFile(atPath path: String) -> Bool
    /// The exclusive advisory lock (flock) on the file at `path`, the one another
    /// program takes while it writes beside it, waiting up to `timeout` seconds.
    /// nil when there is no such file: it is never created. Throws when the file
    /// is there but the lock is not had in time.
    func lockExisting(atPath path: String, timeout: TimeInterval) throws -> (any HeldLock)?
    /// The exclusive advisory lock (flock) on the file at `path`, which is made
    /// when it is not there, taken without waiting. nil when another open file
    /// holds it, in this process or another. Throws when the file can be neither
    /// made nor opened. A process that ends lets its lock go with it.
    func lockCreating(atPath path: String) throws -> (any HeldLock)?
    /// The exclusive advisory lock (flock) on the file at `path`, made owner-only
    /// (0600) when it is not there, waiting up to `timeout` seconds. Throws when
    /// the file can be neither made nor opened, or the lock is not had in time.
    func lockCreating(atPath path: String, timeout: TimeInterval) throws -> any HeldLock
}

public enum PathPresence: Sendable, Equatable {
    case absent
    case present
    /// The file system could not say: what is there may not be read, and must
    /// not be written over or forgotten.
    case unknown
}

/// A lock held until `release`.
public protocol HeldLock: Sendable {
    func release()
}

extension FileSystem {
    public func isExecutableFile(atPath path: String) -> Bool {
        fileExists(atPath: path) && !isDirectory(atPath: path)
    }

    public func lockExisting(atPath path: String, timeout: TimeInterval) throws -> (any HeldLock)? {
        try LocalFileSystem().lockExisting(atPath: path, timeout: timeout)
    }

    public func lockCreating(atPath path: String) throws -> (any HeldLock)? {
        try LocalFileSystem().lockCreating(atPath: path)
    }

    public func lockCreating(atPath path: String, timeout: TimeInterval) throws -> any HeldLock {
        try LocalFileSystem().lockCreating(atPath: path, timeout: timeout)
    }

    public func writeOwnerOnly(_ data: Data, toPath path: String) throws {
        try LocalFileSystem().writeOwnerOnly(data, toPath: path)
    }

    public func presence(atPath path: String) -> PathPresence {
        LocalFileSystem().presence(atPath: path)
    }

    public func rename(atPath path: String, toPath destination: String) throws {
        try LocalFileSystem().rename(atPath: path, toPath: destination)
    }

    /// Anything but a file the file system says is not there.
    public func mayExist(atPath path: String) -> Bool {
        presence(atPath: path) != .absent
    }
}

// MARK: - Log

public protocol LogSink: Sendable {
    func log(_ message: String)
}
