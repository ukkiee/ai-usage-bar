import Foundation
import Testing
@testable import UsageCore

/// Stops the first caller of `hold()` once armed, the way a slow disk would,
/// until `open()`, so a test can act at that moment.
///
/// Hold only where the code holds none of its own locks: those are shared by
/// every test in the run, and tests stuck behind a held one can use up the
/// threads the test itself needs to go on.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed: Bool
    private var held = false
    private let release = DispatchSemaphore(value: 0)

    init(armed: Bool = true) { self.armed = armed }

    deinit { release.signal() }

    var reached: Bool { lock.withLock { held } }

    func arm() { lock.withLock { armed = true } }

    /// Lets the held caller go on. Waiting is capped, so a test that never
    /// opens the gate still ends.
    func open() { release.signal() }

    func hold() {
        let stops = lock.withLock {
            guard armed, !held else { return false }
            held = true
            return true
        }
        if stops {
            HoldsAThread.check()
            _ = release.wait(timeout: .now() + 5)
        }
    }

    /// Holds the first read of a file whose path ends with `suffix`.
    static func onRead(_ suffix: String, on machine: FakeMachine, armed: Bool = true) -> Gate {
        let gate = Gate(armed: armed)
        machine.files.beforeRead { [weak gate] path in if path.hasSuffix(suffix) { gate?.hold() } }
        return gate
    }
}

/// The engine's jobs in order when they overlap (AC-2, AC-4, AC-7, AC-31): the
/// restore at launch is one of them, the hidden check comes right before each
/// request, and an Account shown again by any path is read.
@Suite(.timeLimit(.minutes(1))) struct EngineOrderTests {
    let state = EngineStateTests()
    var machine: FakeMachine { state.machine }
    var now: Double { state.now }

    // MARK: The restore at launch

    @Test(.holdsAThread) func aRestoreThatEndsAfterARefreshStartedDoesNotPutBackTheLoginItRotated() async throws {
        machine.makeCodexAccount(".codex", token: Codex.jwt(exp: now + 60, tag: "old"), refreshToken: "old-refresh")
        machine.makeCodexAccount(".codex-z")
        machine.http.reply(to: EngineStateTests.tokenURL, body: Fixture.body(["access_token": Codex.jwt(exp: now + 8 * 3600, tag: "new"), "refresh_token": "new-refresh"]))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let gate = Gate.onRead("/.codex-z/auth.json", on: machine)
        let engine = UsageEngine(environment: machine.environment)

        let restoring = Task { await engine.restore() }
        try await machine.waitUntil("the restore is reading the second login") { gate.reached }
        let refreshing = Task { await engine.refresh() }
        // A refresh that does not wait for the restore gets this long to end first.
        let refreshed = Box<Bool>()
        Task { _ = await refreshing.value; refreshed.set(true) }
        for _ in 0..<500 where refreshed.value == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        gate.open()
        _ = try await machine.finish(restoring, "the restore ends")
        _ = try await machine.finish(refreshing, "the refresh ends")
        _ = try await state.hideAndShowAgain(".codex", on: engine)

        #expect(state.requests(to: EngineStateTests.tokenURL) == 1)
    }

    // MARK: Hidden right before a request

    @Test(.holdsAThread) func aCodexAccountHiddenBeforeItsTokenRequestGoesOutSendsNone() async throws {
        machine.makeCodexAccount(".codex", token: Codex.jwt(exp: now + 60, tag: "old"), refreshToken: "old-refresh")
        machine.http.reply(to: EngineStateTests.tokenURL, body: Fixture.body(["access_token": Codex.jwt(exp: now + 8 * 3600, tag: "new"), "refresh_token": "new-refresh"]))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        // Held where the token refresh checks the token's expiry, right after
        // it reads its record and before it writes one, outside their locks.
        let gate = Gate(armed: false)
        machine.files.beforeRead { [weak gate] path in if path.hasSuffix("/rotation-lost.json") { gate?.arm() } }
        machine.clock.beforeNow { [weak gate] in gate?.hold() }
        let engine = UsageEngine(environment: machine.environment)

        let refreshing = Task { await engine.refresh() }
        try await machine.waitUntil("the token refresh is checking the expiry") { gate.reached }
        try state.hide(".codex")
        let hidden = await engine.settingsChanged()
        gate.open()
        let snapshot = try await machine.finish(refreshing, "the refresh ends")

        #expect(state.account(hidden, ".codex")?.isHidden == true)
        #expect(state.requests(to: EngineStateTests.tokenURL) == 0)
        #expect(state.requests(to: Codex.usageURL) == 0)
        #expect(state.account(snapshot, ".codex")?.isHidden == true)
    }

    @Test(.holdsAThread) func aClaudeAccountHiddenBeforeClaudeCodeStartsGetsNoDelegatedRefresh() async throws {
        machine.makeClaudeAccount(".claude", token: "old", expiresAtMs: (now - 60) * 1000)
        state.claudeCodeRenews(".claude", to: "new")
        state.installClaude()
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        // Held as the folder Claude Code runs in is made: after the attempt is
        // on record, right before Claude Code would start.
        let gate = Gate()
        machine.files.beforeCreateDirectory { [weak gate] path in if path.hasSuffix("/claude-probe") { gate?.hold() } }
        let engine = UsageEngine(environment: machine.environment)

        let refreshing = Task { await engine.refresh() }
        try await machine.waitUntil("the Delegated Refresh is about to start Claude Code") { gate.reached }
        try state.hide(".claude")
        _ = await engine.settingsChanged()
        gate.open()
        _ = try await machine.finish(refreshing, "the refresh ends")

        #expect(machine.terminal.requests.isEmpty)
        #expect(state.requests(to: Claude.usageURL) == 0)
    }

    // MARK: Shown again by any path

    @Test(.holdsAThread) func anAccountShownAgainWhileARediscoveryReadsItsLoginIsRead() async throws {
        machine.makeCodexAccount(".codex")
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        try state.hide(".codex")
        let gate = Gate.onRead("/.codex/auth.json", on: machine, armed: false)
        let engine = UsageEngine(environment: machine.environment)
        _ = await engine.restore()

        gate.arm()
        let discovering = Task { await engine.rediscover() }
        try await machine.waitUntil("the discovery is reading the login") { gate.reached }
        try state.hide(".codex", false)
        gate.open()
        _ = try await machine.finish(discovering, "the discovery ends")
        let snapshot = await engine.settingsChanged()

        #expect(state.requests(to: Codex.usageURL) == 1)
        #expect(state.account(snapshot, ".codex")?.reading != nil)
    }

    // MARK: A refresh asked for during another job

    /// What the panel's button and ⌘R rely on: pressed while a new discovery
    /// reads an Account, they are not dropped, and presses meanwhile make one
    /// refresh once it ends.
    @Test func refreshesAskedForDuringARediscoveryRunOnceItEnds() async throws {
        try state.twoClaudeAccounts(subHidden: false)
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.http.holdReplies()

        let discovering = Task { await engine.rediscover(reading: machine.path(".claude-sub")) }
        try await machine.waitUntil("the discovery's read is out") { machine.http.heldCount == 1 }
        let first = Task { await engine.refresh() }
        let second = Task { await engine.refresh() }
        try await Task.sleep(nanoseconds: 50_000_000)
        let mainDuring = state.requests(bearer: "main")
        machine.http.releaseReplies()
        _ = try await machine.finish(discovering, "the discovery ends")
        _ = try await machine.finish(first, "the first refresh ends")
        _ = try await machine.finish(second, "the second refresh ends")

        #expect(mainDuring == 1)
        #expect(state.requests(bearer: "main") == 2)
        #expect(state.requests(bearer: "sub") == 3)
    }
}
