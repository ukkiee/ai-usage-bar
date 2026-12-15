import Darwin
import Foundation
import UsageCore

/// Starts programs on a real pseudo-terminal with `forkpty`. The child becomes a
/// session leader with the terminal as its controlling terminal, so its process
/// group is everything it starts, and stopping that group stops all of it.
public struct PTYLauncher: TerminalLauncher {
    public init() {}

    public func start(_ request: TerminalRequest) throws -> any TerminalSession {
        try PTYSession.start(request)
    }
}

/// The process groups of CLI logins not yet stopped. A login the X let go
/// ends its group behind the screen; if the app exits first, `exit` ends what
/// is left with SIGKILL. A Delegated Refresh is not listed: killing it while
/// it stores a new token would be a logout (ADR 0002).
package final class LiveGroups: @unchecked Sendable {
    package static let shared = LiveGroups(endsAtExit: true)
    private let lock = NSLock()
    private var groups: Set<pid_t> = []

    package init(endsAtExit: Bool = false) {
        if endsAtExit { atexit { LiveGroups.shared.killAll() } }
    }

    package func add(_ group: pid_t) { lock.withLock { _ = groups.insert(group) } }
    package func remove(_ group: pid_t) { lock.withLock { _ = groups.remove(group) } }
    package func contains(_ group: pid_t) -> Bool { lock.withLock { groups.contains(group) } }

    package func killAll() {
        for group in lock.withLock({ groups }) { killpg(group, SIGKILL) }
    }
}

public final class PTYSession: TerminalSession, @unchecked Sendable {
    public let processIdentifier: pid_t
    private let descriptor: Int32
    private let lock = NSLock()
    private var closed = false
    /// Set as `stop` begins: a write still under way gives up.
    private var stopping = false
    /// What the first `stop` found: the leader reaped and its group empty.
    private var groupEnded = false

    /// Held from `forkpty` until its descriptor is close-on-exec. `forkpty`
    /// makes the descriptor without the flag, and a program another thread
    /// started in between would keep a copy: the terminal would then never hang
    /// up on its program once the session lets go, and a CLI that ignores TERM
    /// would outlive the app.
    private static let forking = NSLock()

    private init(processIdentifier: pid_t, descriptor: Int32) {
        self.processIdentifier = processIdentifier
        self.descriptor = descriptor
    }

    deinit {
        if !closed { Darwin.close(descriptor) }
    }

    static func start(_ request: TerminalRequest) throws -> PTYSession {
        guard FileManager.default.isExecutableFile(atPath: request.executable) else {
            throw ProcessError.couldNotStart("\(request.executable) is not an executable file")
        }
        // Everything the child needs is built before the fork: between fork and
        // exec only async-signal-safe calls are allowed, so no Swift allocation.
        let path = strdup(request.executable)
        let directory = strdup(request.currentDirectory)
        let argv = ([request.executable] + request.arguments).map { strdup($0) } + [nil]
        let envp = request.environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            free(path)
            free(directory)
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var size = winsize(ws_row: request.rows, ws_col: request.columns, ws_xpixel: 0, ws_ypixel: 0)
        var descriptor: Int32 = -1
        var unblocked: sigset_t = 0
        let pid = argv.withUnsafeBufferPointer { argvBuffer in
            envp.withUnsafeBufferPointer { envpBuffer in
                forking.withLock {
                    let pid = forkpty(&descriptor, nil, nil, &size)
                    if pid == 0 {
                        // A program on a terminal starts with signals as a shell
                        // would give them: one ignored by whoever started the app
                        // (`nohup`, an agent's shell) would otherwise carry over
                        // through exec, and an ignored SIGHUP keeps the program
                        // alive after its terminal hangs up.
                        _ = Darwin.signal(SIGHUP, SIG_DFL)
                        _ = Darwin.signal(SIGINT, SIG_DFL)
                        _ = Darwin.signal(SIGQUIT, SIG_DFL)
                        _ = Darwin.signal(SIGTERM, SIG_DFL)
                        _ = Darwin.signal(SIGPIPE, SIG_DFL)
                        _ = Darwin.signal(SIGTSTP, SIG_DFL)
                        _ = Darwin.signal(SIGTTIN, SIG_DFL)
                        _ = Darwin.signal(SIGTTOU, SIG_DFL)
                        _ = sigprocmask(SIG_SETMASK, &unblocked, nil)
                        if chdir(directory) != 0 { _exit(126) }
                        execve(path, argvBuffer.baseAddress, envpBuffer.baseAddress)
                        _exit(127)
                    }
                    if pid > 0 { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
                    return pid
                }
            }
        }
        guard pid > 0 else { throw ProcessError.couldNotStart("forkpty failed: errno \(errno)") }
        // Non-blocking, so a write to a program that reads nothing waits in
        // `poll` and sees `stop` instead of blocking for good.
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        return PTYSession(processIdentifier: pid, descriptor: descriptor)
    }

    public func read(waiting seconds: Double) async -> TerminalRead {
        await onBackgroundThread { self.readNow(waiting: seconds) }
    }

    public func write(_ data: Data) async {
        await onBackgroundThread {
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    // Under the lock: `stop` closes the descriptor, and its
                    // number may name another file right after.
                    let attempt: (written: Int, error: Int32)? = self.lock.withLock {
                        guard !self.stopping, !self.closed else { return nil }
                        let written = Darwin.write(self.descriptor, raw.baseAddress! + offset, raw.count - offset)
                        return (written, errno)
                    }
                    guard let attempt else { return }
                    if attempt.written > 0 {
                        offset += attempt.written
                    } else if attempt.written < 0, attempt.error == EINTR || attempt.error == EAGAIN {
                        // The terminal is full: wait a little for the program
                        // to read, then look again whether it is being stopped.
                        var target = pollfd(fd: self.descriptor, events: Int16(POLLOUT), revents: 0)
                        _ = poll(&target, 1, 100)
                    } else {
                        return
                    }
                }
            }
        }
    }

    @discardableResult
    public func stop(grace: Double) async -> Bool {
        await onBackgroundThread { self.stopNow(grace: grace) }
    }

    private func readNow(waiting seconds: Double) -> TerminalRead {
        var target = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&target, 1, Int32(max(0, seconds) * 1000))
        if ready == 0 { return .quiet }
        if ready < 0 { return errno == EINTR ? .quiet : .exited }
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count > 0 { return .output(Data(buffer[0..<count])) }
        if count < 0, errno == EINTR || errno == EAGAIN { return .quiet }
        // 0, or EIO once the program has closed its side.
        return .exited
    }

    private func stopNow(grace: Double) -> Bool {
        let done = lock.withLock { () -> Bool? in
            stopping = true
            return closed ? groupEnded : nil
        }
        if let done { return done }
        var ended = false
        defer {
            lock.withLock {
                groupEnded = ended
                closed = true
                Darwin.close(descriptor)
            }
            LiveGroups.shared.remove(processIdentifier)
        }
        // Done once the program is reaped and its group is empty: what it
        // started may outlive it, and the program returning early must not
        // leave that running.
        var leaderReaped = false
        for signal in [SIGTERM, SIGKILL] {
            killpg(processIdentifier, signal)
            // Uptime, not the wall clock: setting the time must not stretch the wait.
            let deadline = ProcessInfo.processInfo.systemUptime + grace
            while ProcessInfo.processInfo.systemUptime < deadline {
                if !leaderReaped { leaderReaped = reaped() }
                if leaderReaped, groupGone() {
                    ended = true
                    return true
                }
                _ = readNow(waiting: 0.1)
            }
        }
        var status: Int32 = 0
        if !leaderReaped { _ = waitpid(processIdentifier, &status, 0) }
        // Past both waits only the leader is waited for: what else of the
        // group is left is not known to have ended.
        ended = groupGone()
        return ended
    }

    public func groupHasEnded() async -> Bool { groupGone() }

    /// No process is left in the program's group. A child that moved itself
    /// to a group of its own is out of reach here.
    private func groupGone() -> Bool {
        killpg(processIdentifier, 0) != 0 && errno == ESRCH
    }

    private func reaped() -> Bool {
        var status: Int32 = 0
        let result = waitpid(processIdentifier, &status, WNOHANG)
        if result == processIdentifier { return true }
        return result < 0 && errno == ECHILD
    }

    private func onBackgroundThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: work()) }
        }
    }
}

extension PTYSession: EndsWithApp {
    /// Its `stop` takes it off the list again.
    package func endWithApp() { LiveGroups.shared.add(processIdentifier) }
}
