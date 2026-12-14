import Foundation
import os

extension Environment {
    /// The real machine. Only the app builds this; tests never do.
    public static func live() -> Environment {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let processes = FoundationProcessRunner()
        var environment = Environment(
            homeDirectory: home,
            clock: SystemClock(),
            timeZone: .current,
            http: URLSessionTransport(),
            keychain: SecurityCLIKeychain(processes: processes),
            processes: processes,
            files: LocalFileSystem(),
            stateDirectory: home + "/Library/Application Support/AI Usage Bar",
            log: SystemLog(),
            terminals: PTYLauncher(),
            variables: ProcessInfo.processInfo.environment,
            cloudDrive: LocalCloudDrive(homeDirectory: home),
            thisMac: LocalMac()
        )
        environment.timeZoneSource = { Self.systemTimeZone() }
        return environment
    }

    /// The system time zone as it is now. Foundation caches the zone it first
    /// read, so the cache is dropped first; `.current` elsewhere in the app then
    /// sees the new zone too.
    static func systemTimeZone() -> TimeZone {
        NSTimeZone.resetSystemTimeZone()
        return TimeZone.current
    }
}

public struct SystemClock: WallClock {
    public init() {}
    public func now() -> Date { Date() }
    /// CLOCK_MONOTONIC counts the time asleep too (CLOCK_UPTIME_RAW does not).
    public func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }
    public func sleep(seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        // timeoutIntervalForRequest alone is an idle timeout; the resource timeout
        // is what caps the whole request.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.timeout
        configuration.timeoutIntervalForResource = request.timeout
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        do {
            let (data, response) = try await session.data(for: urlRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return HTTPResponse(status: status, body: data)
        } catch let error as URLError where error.code == .timedOut {
            throw HTTPError.timedOut
        } catch {
            throw HTTPError.unreachable(String(describing: error))
        }
    }
}

/// Reads through Apple's signed `security` tool, the way Claude Code's own item
/// is readable without a prompt (ADR 0001). Never asks it to write.
public struct SecurityCLIKeychain: KeychainReader {
    public static let securityPath = "/usr/bin/security"
    /// `security`'s "The specified item could not be found in the keychain."
    static let itemNotFound: Int32 = 44
    /// Seconds a read waits for `security`, which a prompt nobody answers can hold.
    public static let readTimeout: Double = 15
    /// The longest a read can take: its time limit, then the runner's stop.
    static let longestRead = readTimeout + FoundationProcessRunner.longestStop

    let processes: any ProcessRunner

    public init(processes: any ProcessRunner) {
        self.processes = processes
    }

    public func readGenericPassword(service: String) async -> KeychainRead {
        let request = ProcessRequest(
            executable: Self.securityPath,
            arguments: ["find-generic-password", "-s", service, "-w"],
            timeout: Self.readTimeout
        )
        do {
            let result = try await processes.run(request)
            switch result.exitCode {
            case 0:
                var text = String(decoding: result.stdout, as: UTF8.self)
                if text.hasSuffix("\n") { text.removeLast() }
                return .found(text)
            case Self.itemNotFound:
                return .notFound
            default:
                return .failed("security exited \(result.exitCode)")
            }
        } catch ProcessError.timedOut {
            return .blocked
        } catch {
            return .failed(String(describing: error))
        }
    }
}

public struct FoundationProcessRunner: ProcessRunner {
    public init() {}

    public func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.executable)
        process.arguments = request.arguments
        if let environment = request.environment { process.environment = environment }
        if let directory = request.currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        return try await withCheckedThrowingContinuation { continuation in
            let finished = OSAllocatedUnfairLock(initialState: false)
            let collected = OSAllocatedUnfairLock(initialState: Data())
            output.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if !chunk.isEmpty { collected.withLock { $0.append(chunk) } }
            }
            process.terminationHandler = { process in
                output.fileHandleForReading.readabilityHandler = nil
                let rest = output.fileHandleForReading.readDataToEndOfFile()
                let data = collected.withLock { $0.append(rest); return $0 }
                let first = finished.withLock { done -> Bool in defer { done = true }; return !done }
                if first { continuation.resume(returning: ProcessResult(exitCode: process.terminationStatus, stdout: data)) }
            }
            do {
                try process.run()
            } catch {
                finished.withLock { $0 = true }
                continuation.resume(throwing: ProcessError.couldNotStart(String(describing: error)))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + request.timeout) {
                let first = finished.withLock { done -> Bool in defer { done = true }; return !done }
                if first {
                    Self.stop(process)
                    continuation.resume(throwing: ProcessError.timedOut)
                }
            }
        }
    }

    /// Seconds a stopped process group gets to end before it is killed.
    static let killGrace: Double = 2
    /// Seconds a killed group gets to be gone before the runner stops waiting.
    static let killWait: Double = 1
    /// The longest `stop` takes, so the longest a timed-out run takes past its limit.
    static let longestStop = killGrace + killWait

    /// Foundation starts the child as the leader of its own process group, and
    /// what it starts itself joins that group: the whole group is asked to
    /// stop, then killed if any of it is left after `killGrace` (a hung CLI
    /// may ignore SIGTERM). Returns once nothing of the group is left, so a
    /// caller told the command timed out never sees it act afterwards; past
    /// `killWait` after the kill only a process that cannot be killed is left.
    /// A child that leads no group of its own gets the signals alone, so the
    /// app's own group is never signalled.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        let target = getpgid(pid) == pid ? -pid : pid
        kill(target, SIGTERM)
        if isGone(target, within: killGrace) { return }
        kill(target, SIGKILL)
        _ = isGone(target, within: killWait)
    }

    /// Polls, blocking the calling thread: whether nothing answers to
    /// `target` (a pid, or a group as its negative) within `seconds` of uptime.
    /// A pid is not handed out again while a group of that id has members.
    private static func isGone(_ target: pid_t, within seconds: Double) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            if kill(target, 0) != 0 && errno == ESRCH { return true }
            if ProcessInfo.processInfo.systemUptime >= end { return false }
            usleep(20_000)
        }
    }
}

public struct LocalFileSystem: FileSystem {
    public init() {}

    public func contents(atPath path: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: path))
    }

    public func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    public func isDirectory(atPath path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    public func contentsOfDirectory(atPath path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path)
    }

    public func symbolicLinkDestination(atPath path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }

    public func resolvingSymlinks(inPath path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// lstat, so a link is looked at itself: one whose target may not be
    /// reached is still there.
    public func presence(atPath path: String) -> PathPresence {
        var info = stat()
        if lstat(path, &info) == 0 { return .present }
        return errno == ENOENT || errno == ENOTDIR ? .absent : .unknown
    }

    public func rename(atPath path: String, toPath destination: String) throws {
        guard Foundation.rename(path, destination) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public func createDirectory(atPath path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    public func writeAtomically(_ data: Data, toPath path: String) throws {
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// The temporary file is made 0600 before a byte goes in, so the data is
    /// never readable by others, not even for a moment.
    public func writeOwnerOnly(_ data: Data, toPath path: String) throws {
        var template = Array(((path as NSString).deletingLastPathComponent + "/.tmp-XXXXXX").utf8CString)
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let temporary = String(cString: template)
        var written = false
        defer { if !written { unlink(temporary) } }
        guard fchmod(fd, 0o600) == 0 else {
            let code = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(temporary, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        written = true
    }

    public func isExecutableFile(atPath path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path) && !isDirectory(atPath: path)
    }

    public func lockExisting(atPath path: String, timeout: TimeInterval) throws -> (any HeldLock)? {
        let fd: Int32
        do {
            fd = try Self.openForLock(path, O_RDONLY)
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
        return try Self.waitForLock(fd, timeout: timeout)
    }

    public func lockCreating(atPath path: String, timeout: TimeInterval) throws -> any HeldLock {
        try Self.waitForLock(Self.openForLock(path, O_RDONLY | O_CREAT, mode: 0o600), timeout: timeout)
    }

    /// Polls rather than blocks, so the wait has an end: flock itself has no
    /// timeout. Closes `fd` when the lock is not had.
    private static func waitForLock(_ fd: Int32, timeout: TimeInterval) throws -> FileLock {
        let deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + UInt64(max(0, timeout) * 1_000_000_000)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR, clock_gettime_nsec_np(CLOCK_MONOTONIC) < deadline else {
                close(fd)
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            usleep(10_000)
        }
        return FileLock(descriptor: fd)
    }

    /// Read-only is enough for flock. O_CLOEXEC keeps the lock out of the
    /// programs the app starts (Claude Code, a CLI login), which would otherwise
    /// go on holding it after the app ends.
    public func lockCreating(atPath path: String) throws -> (any HeldLock)? {
        let fd = try Self.openForLock(path, O_RDONLY | O_CREAT, mode: 0o644)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            close(fd)
            if code == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return FileLock(descriptor: fd)
    }

    /// Opens a lock file without waiting: a plain open of a pipe no one writes
    /// to (a hand-made one in its place) waits for a writer for good, and the
    /// app opens `instance.lock` before it has a Menu-Bar Item. Anything but a
    /// file or a folder is refused (EFTYPE); a link is followed. A folder locks
    /// like a file on macOS, so it stays a lock.
    private static func openForLock(_ path: String, _ flags: Int32, mode: mode_t = 0) throws -> Int32 {
        let fd = open(path, flags | O_NONBLOCK | O_CLOEXEC, mode)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        let kind = fstat(fd, &info) == 0 ? info.st_mode & S_IFMT : 0
        guard kind == S_IFREG || kind == S_IFDIR else {
            close(fd)
            throw POSIXError(.EFTYPE)
        }
        return fd
    }
}

/// An flock held on an open file; closing the file lets it go.
final class FileLock: HeldLock, @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32?

    init(descriptor: Int32) { self.descriptor = descriptor }

    deinit { release() }

    func release() {
        lock.withLock {
            guard let fd = descriptor else { return }
            descriptor = nil
            flock(fd, LOCK_UN)
            close(fd)
        }
    }
}

public struct SystemLog: LogSink {
    private static let logger = Logger(subsystem: "io.github.ukkiee.ai-usage-bar", category: "core")
    public init() {}
    public func log(_ message: String) {
        Self.logger.notice("\(message, privacy: .public)")
    }
}
