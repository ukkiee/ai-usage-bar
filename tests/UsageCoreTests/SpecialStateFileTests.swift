import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// A file place in the state folder holding something that is neither a file
/// nor a folder (a pipe no one writes to, say) is never waited on:
/// `instance.lock` then is a lock that cannot be opened, any other state file
/// one that cannot be read (G12, AC-36, spec 4.14). Each wait has a limit, past
/// which the pipe gets a writer so a stuck open goes on and the test fails
/// rather than hangs. Foundation's read already refuses a pipe without
/// waiting; the read cases keep it so.
@Suite(.timeLimit(.minutes(1))) struct SpecialStateFileTests {
    let machine = FakeMachine()

    func makePipe(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try #require(mkfifo(path, 0o644) == 0, "mkfifo \(path)")
    }

    func isPipe(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFIFO
    }

    @Test func aLockThatIsAPipeIsALockThatCannotBeOpened() async throws {
        let lock = machine.state + "/instance.lock"
        try makePipe(lock)
        let environment = machine.environment
        let outcome = await finishes(within: 5, pipes: [lock]) { () -> String in
            switch SecondLaunch.holdStateFolder(environment) {
            case .held(let held): held.release(); return "held"
            case .heldElsewhere: return "heldElsewhere"
            case .unavailable: return "unavailable"
            }
        }
        #expect(outcome == "unavailable")
    }

    /// A link to a device (`/dev/null`, which flock accepts) is no lock file
    /// either.
    @Test func aLockThatIsADeviceIsALockThatCannotBeOpened() async throws {
        let lock = machine.state + "/instance.lock"
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: lock, withDestinationPath: "/dev/null")
        let environment = machine.environment
        let outcome = await finishes(within: 5, pipes: []) { () -> String in
            switch SecondLaunch.holdStateFolder(environment) {
            case .held(let held): held.release(); return "held"
            case .heldElsewhere: return "heldElsewhere"
            case .unavailable: return "unavailable"
            }
        }
        #expect(outcome == "unavailable")
    }

    @Test func aSettingsFileThatIsAPipeIsSetAsideAsUnreadable() async throws {
        let store = SettingsStore(environment: machine.environment)
        try makePipe(store.path)
        let loaded = await finishes(within: 5, pipes: [store.path]) { store.load() }
        #expect(loaded == AppSettings())
        #expect(isPipe(store.setAsidePath), "the pipe itself is set aside")
        #expect(store.mayNotKnowAddedFolders)
    }

    /// Every state file a round reads is a pipe: the round ends and still
    /// reads the Account.
    @Test func aRoundDoesNotWaitOnStateFilesThatArePipes() async throws {
        let now = machine.clock.now().timeIntervalSince1970
        let codex = machine.path(".codex")
        try FileManager.default.createDirectory(atPath: codex, withIntermediateDirectories: true)
        machine.writeJSON(Codex.auth(token: Codex.jwt(exp: now + 3600, tag: "codex"), refreshToken: "codex-refresh", accountID: nil), to: codex + "/auth.json")
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let names = ["readings.json", "settings.json", "delegated-refresh.json", "rotation-lost.json", "login-copies.json", "prices.json", "prices-downloaded.json"]
        let pipes = names.map { machine.state + "/" + $0 }
        for pipe in pipes { try makePipe(pipe) }
        let environment = machine.environment
        let snapshot = await finishes(within: 10, pipes: pipes) { await UsageEngine(environment: environment).refresh() }
        let account = try #require(snapshot?.accounts.first, "the round ended")
        #expect(account.reading != nil)
    }

    /// The same opens serve the login files under the home folder: a file and
    /// a link to one read as they always have; a pipe in their place neither
    /// reads nor locks.
    @Test func filesAndLinksToFilesReadAndAPipeNeitherReadsNorLocks() async throws {
        let files = LocalFileSystem()
        let plain = machine.home + "/plain.json"
        let link = machine.home + "/link.json"
        let pipe = machine.home + "/auth.lock"
        try Data("{}".utf8).write(to: URL(fileURLWithPath: plain))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: plain)
        try makePipe(pipe)

        #expect(try files.contents(atPath: plain) == Data("{}".utf8))
        #expect(try files.contents(atPath: link) == Data("{}".utf8))
        let read = await finishes(within: 5, pipes: [pipe]) { (try? files.contents(atPath: pipe)) == nil ? "unreadable" : "read" }
        #expect(read == "unreadable")
        let locked = await finishes(within: 5, pipes: [pipe]) { () -> String in
            do {
                let held = try files.lockExisting(atPath: pipe, timeout: 0.1)
                held?.release()
                return "locked"
            } catch {
                return "refused"
            }
        }
        #expect(locked == "refused")
    }
}

private final class Outcome<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?
    var value: T? { lock.withLock { stored } }
    func set(_ value: T) { lock.withLock { stored = value } }
}

/// `work`'s result, or nil when it has not returned within `seconds`. Then
/// each of `pipes` is opened for writing and closed until `work` returns: an
/// open stuck waiting for a writer goes on, so nothing is left hanging.
func finishes<T: Sendable>(within seconds: Double, pipes: [String], _ work: @escaping @Sendable () async -> T) async -> T? {
    let outcome = Outcome<T>()
    let task = Task.detached { outcome.set(await work()) }
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let value = outcome.value { return value }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    if let value = outcome.value { return value }
    for _ in 0..<1000 where outcome.value == nil {
        for pipe in pipes {
            let fd = open(pipe, O_WRONLY | O_NONBLOCK)
            if fd >= 0 { close(fd) }
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    await task.value
    return nil
}
