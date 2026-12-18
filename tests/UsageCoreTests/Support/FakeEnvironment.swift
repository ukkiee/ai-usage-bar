import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The fake machines' folders still on disk. A machine a test never lets go of
/// (a closure it handed out captures it, say) gets no deinit, so what is left
/// here is removed as the test process exits.
private final class MachineFolders: @unchecked Sendable {
    static let shared = MachineFolders()
    private let lock = NSLock()
    private var roots: Set<String> = []

    private init() {
        atexit { MachineFolders.shared.removeAll() }
    }

    func add(_ root: String) {
        lock.withLock { _ = roots.insert(root) }
    }

    func remove(_ root: String) {
        lock.withLock { _ = roots.remove(root) }
        try? FileManager.default.removeItem(atPath: root)
    }

    private func removeAll() {
        let left = lock.withLock { () -> Set<String> in defer { roots = [] }; return roots }
        for root in left { try? FileManager.default.removeItem(atPath: root) }
    }
}

/// A whole fake machine: a temporary home folder on disk, a clock that only moves
/// when told to, and recording stand-ins for HTTP, the Keychain and processes.
final class FakeMachine: @unchecked Sendable {
    let root: String
    let home: String
    let state: String
    let clock: FakeClock
    let http = FakeHTTP()
    let keychain = FakeKeychain()
    let processes = FakeProcessRunner()
    let terminal: FakeTerminal
    /// The app's own environment variables.
    var variables: [String: String] = [:]
    let files: RecordingFileSystem
    let log = RecordingLog()
    let cloud: FakeCloudDrive
    var mac = FakeMac()

    /// 2026-12-01 09:14:03 UTC, the moment claude-usage-1.json was captured.
    static let sampleMoment = Date(timeIntervalSince1970: 1_796_116_443)

    init(now: Date = FakeMachine.sampleMoment) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("usagecore-\(UUID().uuidString)").path
        root = base
        home = base + "/home"
        state = base + "/state"
        try! FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        MachineFolders.shared.add(base)
        clock = FakeClock(now: now)
        terminal = FakeTerminal(clock: clock)
        files = RecordingFileSystem(systemRoot: base + "/system")
        cloud = FakeCloudDrive(root: home + "/Library/Mobile Documents/com~apple~CloudDocs", clock: clock)
    }

    deinit {
        MachineFolders.shared.remove(root)
    }

    var environment: Environment {
        Environment(
            homeDirectory: home,
            clock: clock,
            timeZone: TimeZone(identifier: "Asia/Seoul")!,
            http: http,
            keychain: keychain,
            processes: processes,
            files: files,
            folders: DarwinFolderInspector(),
            stateDirectory: state,
            log: log,
            terminals: terminal,
            variables: variables,
            cloudDrive: cloud,
            thisMac: mac
        )
    }

    var claudeHome: String { home + "/.claude" }

    /// A Default Claude Account folder, optionally with a `.credentials.json`.
    func makeClaudeHome(fileCredential: [String: Any]? = nil, at path: String? = nil) {
        let folder = path ?? claudeHome
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if let fileCredential {
            writeJSON(["claudeAiOauth": fileCredential], to: folder + "/.credentials.json")
        }
    }

    func writeJSON(_ object: Any, to path: String) {
        let data = try! JSONSerialization.data(withJSONObject: object)
        try! data.write(to: URL(fileURLWithPath: path))
    }

    func keychainCredential(_ oauth: [String: Any], service: String = "Claude Code-credentials") {
        let data = try! JSONSerialization.data(withJSONObject: ["claudeAiOauth": oauth])
        keychain.items[service] = .found(String(decoding: data, as: UTF8.self))
    }

    /// Paths under the user's home that anything wrote to.
    var writesUnderHome: [String] {
        files.writes.filter { $0.hasPrefix(home + "/") }
    }

    /// Up to two seconds of real time for `condition`. If it never holds, every
    /// held reply and every sleeper on the clock is let go, so whatever waits on
    /// them ends instead of hanging, and the test fails.
    func waitUntil(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(nanoseconds: 1_000_000) }
        guard !condition() else { return }
        releaseEverything()
        Issue.record("never happened: \(what)", sourceLocation: sourceLocation)
        throw WaitTimedOut(what: what)
    }

    /// The task's value, or a failed test (see `waitUntil`) when it does not end.
    func finish<T: Sendable>(_ task: Task<T, Never>, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> T {
        let result = Box<T>()
        Task { result.set(await task.value) }
        try await waitUntil(what, sourceLocation: sourceLocation) { result.value != nil }
        return result.value!
    }

    func releaseEverything() {
        http.releaseReplies()
        clock.wakeEveryone()
    }
}

struct WaitTimedOut: Error {
    let what: String
}

final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?
    var value: T? { lock.withLock { stored } }
    func set(_ value: T) { lock.withLock { stored = value } }
}

final class FakeClock: WallClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    /// Moves only with `advance`: setting the wall clock leaves it where it is.
    /// Starts at the wall clock's seconds, so the two add up alike until one is set.
    private var ticks: TimeInterval
    /// Deadlines are on `ticks`: a real sleep runs on the monotonic clock, so
    /// setting the wall clock neither hastens nor delays one.
    private var sleepers: [(deadline: TimeInterval, continuation: CheckedContinuation<Void, Error>)] = []
    private(set) var requestedSleeps: [Double] = []
    private var nowHook: (@Sendable () -> Void)?

    init(now: Date) {
        current = now
        ticks = now.timeIntervalSince1970
    }

    deinit {
        sleepers.forEach { $0.continuation.resume(throwing: CancellationError()) }
    }

    /// Runs as the wall clock is read, before the reading: something else on
    /// the machine acting at that moment.
    func beforeNow(_ hook: @escaping @Sendable () -> Void) { lock.withLock { nowHook = hook } }

    func now() -> Date {
        let hook = lock.withLock { nowHook }
        hook?()
        return lock.withLock { current }
    }

    /// Sets the wall clock alone, the way a person or the network sets the time.
    func set(_ date: Date) { lock.withLock { current = date } }

    func uptime() -> TimeInterval { lock.withLock { ticks } }

    func sleep(seconds: Double) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.withLock {
                requestedSleeps.append(seconds)
                sleepers.append((ticks + seconds, continuation))
            }
        }
    }

    var sleeperCount: Int { lock.withLock { sleepers.count } }

    /// Wakes every sleeper without moving time, as if each sleep had run out.
    func wakeEveryone() {
        let all: [CheckedContinuation<Void, Error>] = lock.withLock {
            defer { sleepers = [] }
            return sleepers.map(\.continuation)
        }
        all.forEach { $0.resume() }
    }

    /// Moves time forward and wakes every sleeper whose deadline has come.
    func advance(by seconds: Double) {
        let due: [CheckedContinuation<Void, Error>] = lock.withLock {
            current = current.addingTimeInterval(seconds)
            ticks += seconds
            let now = ticks
            let ready = sleepers.filter { $0.deadline <= now }.map(\.continuation)
            sleepers.removeAll { $0.deadline <= now }
            return ready
        }
        due.forEach { $0.resume() }
    }
}

/// Answers by URL with scripted replies and records every request. A reply can
/// be held back until the test releases it, to observe a refresh in flight.
final class FakeHTTP: HTTPTransport, @unchecked Sendable {
    enum Reply {
        case response(HTTPResponse)
        case error(HTTPError)
        /// Never answers; times out when the clock passes the request's limit.
        case stall(FakeClock)
    }

    private let lock = NSLock()
    private var replies: [String: Reply] = [:]
    private var held: [CheckedContinuation<Void, Never>] = []
    private var holding = false
    private(set) var requests: [HTTPRequest] = []
    private var sendHook: (@Sendable (HTTPRequest) -> Void)?

    /// Runs as each request goes out, before its reply: something else on the
    /// machine acting while a request is in flight.
    func onSend(_ hook: @escaping @Sendable (HTTPRequest) -> Void) { lock.withLock { sendHook = hook } }

    func reply(to url: String, _ reply: Reply) { lock.withLock { replies[url] = reply } }

    /// A reply for one access token only, for Accounts that share a URL.
    func reply(to url: String, bearer token: String, _ reply: Reply) {
        lock.withLock { replies[url + " Bearer " + token] = reply }
    }

    func reply(to url: String, bearer token: String, status: Int = 200, body: Data) {
        reply(to: url, bearer: token, .response(HTTPResponse(status: status, body: body)))
    }

    func reply(to url: String, status: Int = 200, body: Data) {
        reply(to: url, .response(HTTPResponse(status: status, body: body)))
    }

    func holdReplies() { lock.withLock { holding = true } }

    func releaseReplies() {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            holding = false
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }

    var requestCount: Int { lock.withLock { requests.count } }
    var heldCount: Int { lock.withLock { held.count } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let hook = lock.withLock {
            requests.append(request)
            return sendHook
        }
        hook?(request)
        // Whether to wait is decided under the same lock `releaseReplies` takes,
        // so a release can never fall between the check and the wait.
        await withCheckedContinuation { continuation in
            let waits = lock.withLock {
                if holding { held.append(continuation) }
                return holding
            }
            if !waits { continuation.resume() }
        }
        let url = request.url.absoluteString
        let reply = lock.withLock { replies[url + " " + (request.headers["Authorization"] ?? "")] ?? replies[url] }
        switch reply {
        case .response(let response): return response
        case .error(let error): throw error
        case .stall(let clock):
            // What a transport does when nothing answers: give up once the
            // request's own time limit has passed on the clock.
            try await clock.sleep(seconds: request.timeout)
            throw HTTPError.timedOut
        case nil: throw HTTPError.unreachable("no scripted reply for \(request.url)")
        }
    }
}

final class FakeKeychain: KeychainReader, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: KeychainRead] = [:]
    private var asked: [String] = []

    var items: [String: KeychainRead] {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }

    var servicesRead: [String] { lock.withLock { asked } }

    func readGenericPassword(service: String) async -> KeychainRead {
        lock.withLock {
            asked.append(service)
            return storage[service] ?? .notFound
        }
    }
}

final class FakeProcessRunner: ProcessRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ProcessRequest] = []
    var handler: @Sendable (ProcessRequest) throws -> ProcessResult = { _ in ProcessResult(exitCode: 0, stdout: Data()) }
    /// When set, a run it refuses is a test issue, whatever `handler` is.
    var allows: (@Sendable (ProcessRequest) -> Bool)? {
        get { lock.withLock { allowed } }
        set { lock.withLock { allowed = newValue } }
    }
    private var allowed: (@Sendable (ProcessRequest) -> Bool)?

    var runs: [ProcessRequest] { lock.withLock { recorded } }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let (handler, allows) = lock.withLock { () -> (@Sendable (ProcessRequest) throws -> ProcessResult, (@Sendable (ProcessRequest) -> Bool)?) in
            recorded.append(request)
            return (self.handler, allowed)
        }
        if let allows, !allows(request) {
            Issue.record("the app ran a process it may not: \(request.executable) \(request.arguments)")
        }
        return try handler(request)
    }
}

/// The real file system (everything lives in the fake machine's temporary
/// folder), with every write recorded.
final class RecordingFileSystem: FileSystem, @unchecked Sendable {
    private let base = LocalFileSystem()
    private let lock = NSLock()
    private var written: [String] = []
    private var writeHook: (@Sendable (String) -> Void)?
    private var readHook: (@Sendable (String) -> Void)?
    private var folderHook: (@Sendable (String) -> Void)?
    /// Where this fake machine keeps folders outside the user's home, such as
    /// `/opt/homebrew/bin`, so the real machine's programs are never found.
    let systemRoot: String

    init(systemRoot: String) { self.systemRoot = systemRoot }

    var writes: [String] { lock.withLock { written } }

    /// Runs as each file is about to be replaced, before the write: something
    /// else on the machine acting at that moment.
    func beforeWrite(_ hook: @escaping @Sendable (String) -> Void) { lock.withLock { writeHook = hook } }

    /// Runs as each file is about to be read: a slow disk, or something else
    /// acting at that moment.
    func beforeRead(_ hook: @escaping @Sendable (String) -> Void) { lock.withLock { readHook = hook } }

    func contents(atPath path: String) throws -> Data {
        let hook = lock.withLock { readHook }
        hook?(path)
        return try base.contents(atPath: path)
    }
    func fileExists(atPath path: String) -> Bool { base.fileExists(atPath: path) }
    func isDirectory(atPath path: String) -> Bool { base.isDirectory(atPath: path) }
    func contentsOfDirectory(atPath path: String) throws -> [String] { try base.contentsOfDirectory(atPath: path) }
    func symbolicLinkDestination(atPath path: String) -> String? { base.symbolicLinkDestination(atPath: path) }
    func resolvingSymlinks(inPath path: String) -> String { base.resolvingSymlinks(inPath: path) }

    func isExecutableFile(atPath path: String) -> Bool {
        let root = (systemRoot as NSString).deletingLastPathComponent
        return base.isExecutableFile(atPath: path.hasPrefix(root + "/") ? path : systemRoot + path)
    }

    /// Runs as each folder is about to be made.
    func beforeCreateDirectory(_ hook: @escaping @Sendable (String) -> Void) { lock.withLock { folderHook = hook } }

    func createDirectory(atPath path: String) throws {
        let hook = lock.withLock {
            written.append(path)
            return folderHook
        }
        hook?(path)
        try base.createDirectory(atPath: path)
    }

    func writeAtomically(_ data: Data, toPath path: String) throws {
        let (hook, refused) = lock.withLock {
            written.append(path)
            return (writeHook, refusedWrites.contains(path))
        }
        hook?(path)
        if refused { throw POSIXError(.EACCES) }
        try base.writeAtomically(data, toPath: path)
    }

    private var refusedWrites: Set<String> = []

    /// Makes every write of `path` fail from now on, as a file the app may not change would.
    func refuseWrites(to path: String) { lock.withLock { _ = refusedWrites.insert(path) } }

    private var renamed: [[String]] = []
    private var refusingRenames = false

    /// Every rename asked of this file system, as `[from, to]`.
    var renames: [[String]] { lock.withLock { renamed } }

    /// Makes every rename fail from now on, as a folder the app may not change would.
    func refuseRenames() { lock.withLock { refusingRenames = true } }

    private var refusingRemovals = false

    /// Makes every file removal fail from now on, as a file the app may not delete would.
    func refuseRemovals() { lock.withLock { refusingRemovals = true } }

    func removeFile(atPath path: String) throws {
        if lock.withLock({ refusingRemovals }) { throw POSIXError(.EACCES) }
        try base.removeFile(atPath: path)
    }

    func rename(atPath path: String, toPath destination: String) throws {
        let refused = lock.withLock {
            renamed.append([path, destination])
            return refusingRenames
        }
        if refused { throw POSIXError(.EACCES) }
        guard Foundation.rename(path, destination) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

final class RecordingLog: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var messages: [String] { lock.withLock { lines } }
    var text: String { messages.joined(separator: "\n") }

    func log(_ message: String) { lock.withLock { lines.append(message) } }
}
