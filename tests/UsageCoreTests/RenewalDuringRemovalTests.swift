import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// Token renewals while an Account is being removed (app-login spec 4.10,
/// AC-10): no Delegated Refresh or Codex token refresh starts for a home
/// being removed, a sign-out waits for one already running, and the home is
/// let go however the removal ends. Claude Code, the CLIs and the token
/// server are fakes; nothing touches a real login, Keychain or Trash.
@Suite(.timeLimit(.minutes(1))) struct RenewalDuringRemovalTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    let cli: FakeSignOutCLI
    var now: Double { machine.clock.now().timeIntervalSince1970 }

    init() {
        cli = FakeSignOutCLI(machine)
        cli.install()
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
    }

    func makeExpiredClaude(_ folder: String) {
        machine.makeClaudeAccount(folder, token: folder + "-old", expiresAtMs: (now - 60) * 1000)
    }

    /// A Codex login a minute from expiry, inside the refresh margin.
    func makeExpiringCodex(_ folder: String) {
        machine.makeCodexAccount(folder, token: Codex.jwt(exp: now + 60, tag: folder), refreshToken: folder + "-refresh", accountID: folder + "-id")
    }

    func refresh(_ environment: Environment? = nil) async -> Snapshot {
        await UsageEngine(environment: environment ?? machine.environment).refresh()
    }

    /// The homes Claude Code was started for, in order.
    var refreshedHomes: [String?] { machine.terminal.requests.map { $0.environment["CLAUDE_CONFIG_DIR"] } }

    /// The refresh tokens sent to the Codex token server.
    var sentRefreshTokens: [String] {
        machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.compactMap { request in
            String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&")
                .first { $0.hasPrefix("refresh_token=") }
                .map { String($0.dropFirst("refresh_token=".count)) }
        }
    }

    // MARK: no renewal starts for a home being removed

    @Test func noDelegatedRefreshStartsForAHomeBeingRemovedWhileOthersStillDo() async {
        makeExpiredClaude(".claude-a")
        makeExpiredClaude(".claude-b")
        let a = machine.path(".claude-a"), b = machine.path(".claude-b")

        RenewalGate.shared.close(a)
        _ = await refresh()
        RenewalGate.shared.open(a)

        #expect(refreshedHomes == [b])

        _ = await refresh()

        #expect(refreshedHomes == [b, a])
    }

    @Test func noCodexTokenRefreshStartsForAHomeBeingRemovedWhileOthersStillDo() async {
        makeExpiringCodex(".codex-a")
        makeExpiringCodex(".codex-b")
        let a = machine.path(".codex-a")

        RenewalGate.shared.close(a)
        _ = await refresh()
        RenewalGate.shared.open(a)

        #expect(sentRefreshTokens == [".codex-b-refresh"])

        _ = await refresh()

        #expect(sentRefreshTokens.filter { $0 == ".codex-a-refresh" }.count == 1)
    }

    // MARK: a sign-out waits for a renewal already running

    /// The engine's environment with Claude Code held running until `release`.
    fileprivate func heldRefresh() -> (Environment, HeldTerminal) {
        let held = HeldTerminal()
        var environment = machine.environment
        environment.terminals = held
        return (environment, held)
    }

    func account(_ folder: String) async throws -> AccountSnapshot {
        let home = machine.path(folder)
        return try #require(await UsageEngine(environment: machine.environment).restore().accounts.first { $0.home == home })
    }

    /// Records, at each sign-out, whether Claude Code was still running then.
    fileprivate func noteSignOuts(against held: HeldTerminal) -> Recorded<Bool> {
        let seen = Recorded<Bool>()
        let signOut = machine.processes.handler
        machine.processes.handler = { request in
            if request.arguments == ["auth", "logout"] { seen.append(held.isRunning) }
            return try signOut(request)
        }
        return seen
    }

    func until(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(condition())
    }

    @Test func theSignOutWaitsForADelegatedRefreshAlreadyRunning() async throws {
        makeExpiredClaude(".claude-a")
        let account = try await account(".claude-a")
        let (environment, held) = heldRefresh()
        let seen = noteSignOuts(against: held)

        let refreshing = Task { await refresh(environment) }
        try await until { held.starts == 1 }
        let removal = AccountRemoval(environment: machine.environment)
        let removing = Task { await removal.remove(account, trasher: FakeTrash()) }
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(cli.signOuts.isEmpty)

        held.release()
        let result = await removing.value
        _ = await refreshing.value

        #expect(result == .removed)
        #expect(seen.values == [false])
    }

    /// Waits until the removal has taken the start of its wait, so the clock
    /// moved after it counts toward the wait.
    func untilTheRemovalWaits() async throws {
        try await until { machine.log.text.contains("waiting for a login renewal") }
    }

    @Test func aRenewalStillRunningPastTheWaitFailsTheSignOutAndChangesNothing() async throws {
        makeExpiredClaude(".claude-a")
        let account = try await account(".claude-a")
        let (environment, held) = heldRefresh()
        let ended = Recorded<RemovalResult>()

        let refreshing = Task { await refresh(environment) }
        try await until { held.starts == 1 }
        let removal = AccountRemoval(environment: machine.environment)
        let removing = Task { ended.append(await removal.remove(account, trasher: FakeTrash())) }
        try await untilTheRemovalWaits()
        // Half a second either side: the fake clock's seconds since 1970 round
        // a sum landing exactly on the limit.
        machine.clock.advance(by: AccountRemoval.renewalWait - 0.5)
        // Only lets a wrong early end show; the wait does not rest on it.
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(ended.values.isEmpty)

        machine.clock.advance(by: 1)
        await removing.value

        #expect(ended.values.first?.offersRemovalWithoutSignOut == true)
        #expect(cli.signOuts.isEmpty)
        #expect(FileManager.default.fileExists(atPath: account.home + "/.credentials.json"))
        held.release()
        _ = await refreshing.value
    }

    /// The refresh ends with its save into `auth.json`, so the sign-out must
    /// find the rotated login already there.
    @Test func theSignOutWaitsForACodexTokenRefreshAlreadySentUntilItIsSaved() async throws {
        makeExpiringCodex(".codex-a")
        let account = try await account(".codex-a")
        let rotated = Codex.jwt(exp: now + 3600, tag: "rotated")
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": rotated, "refresh_token": ".codex-a-rotated"]))
        let held = HeldTokenServer(machine.http, url: Self.tokenURL)
        var environment = machine.environment
        environment.http = held
        let seen = Recorded<Bool>()
        let signOut = machine.processes.handler
        let files = machine.files
        machine.processes.handler = { request in
            if request.arguments == ["logout"] { seen.append(CodexAuth.read(home: account.home, files: files)?.accessToken == rotated) }
            return try signOut(request)
        }

        let refreshing = Task { await refresh(environment) }
        try await until { held.isOut }
        let removal = AccountRemoval(environment: machine.environment)
        let removing = Task { await removal.remove(account, trasher: FakeTrash()) }
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(cli.signOuts.isEmpty)

        held.release()
        let result = await removing.value
        _ = await refreshing.value

        #expect(result == .removed)
        #expect(seen.values == [true])
    }

    /// Played at its slowest, a Delegated Refresh still lets its home go
    /// within the sign-out's wait, two seconds to spare: the last credential
    /// check before the deadline and the read after the stop each take the
    /// Keychain read's whole limit, and the stop waits out both its signals
    /// the way the live terminal does (`PTYLauncher.stopNow`).
    @Test func aDelegatedRefreshAtItsSlowestEndsWithinTheWait() async throws {
        makeExpiredClaude(".claude-a")
        let account = try await account(".claude-a")
        guard case .found(let stale) = await ClaudeCredentialStore(environment: machine.environment).lookup(home: account.home) else {
            Issue.record("no stale login to refresh")
            return
        }
        machine.terminal.play.refresh = .never
        let timing = DelegatedRefreshTiming()
        let started = Box<Double>()
        let clock = machine.clock
        machine.terminal.onStart = { _ in started.set(clock.uptime()) }
        var environment = machine.environment
        environment.terminals = SlowStopTerminal(machine.terminal, clock: clock)
        environment.keychain = SlowKeychain(machine.keychain, clock: clock) { now in
            started.value.map { now - $0 >= timing.deadline - timing.check } ?? false
        }

        _ = await DelegatedRefresh(environment: environment).run(account, replacing: stale, mayAsk: { true })

        let held = clock.uptime() - (try #require(started.value))
        #expect(held >= timing.deadline)
        #expect(held + 2 <= AccountRemoval.renewalWait, "held \(held) s; waits \(AccountRemoval.renewalWait) s")
    }

    // MARK: a login started during the wait

    @Test func aLoginStartedWhileTheSignOutWaitsStopsTheRemovalBeforeAnySignOut() async throws {
        makeExpiringCodex(".codex-a")
        let account = try await account(".codex-a")
        let home = account.home
        // A renewal of the home already running holds the sign-out back.
        try #require(RenewalGate.shared.enter(home))
        var renewing = true
        defer { if renewing { RenewalGate.shared.leave(home) } }
        let removing = Task { await AccountRemoval(environment: machine.environment).remove(account, trasher: FakeTrash()) }
        try await untilTheRemovalWaits()

        // A CLI login takes the folder, as `CLILogin` does before it starts.
        try #require(await FolderLogins.shared.enter(home, real: machine.files.resolvingSymlinks(inPath: home)))
        defer { FolderLogins.shared.leave(home) }
        RenewalGate.shared.leave(home)
        renewing = false
        let result = await removing.value

        #expect(result == .loggingIn)
        #expect(cli.signOuts.isEmpty)
        #expect(FileManager.default.fileExists(atPath: home + "/auth.json"))
    }

    // MARK: the home is let go however the removal ends

    @Test func aFailedSignOutLetsTheNextRefreshStart() async throws {
        makeExpiredClaude(".claude-a")
        let a = machine.path(".claude-a")
        let account = try await account(".claude-a")
        cli.behavior = .exits(1)
        let closedDuringSignOut = Recorded<Bool>()
        let signOut = machine.processes.handler
        machine.processes.handler = { request in
            if request.arguments == ["auth", "logout"] { closedDuringSignOut.append(RenewalGate.shared.isClosed(a)) }
            return try signOut(request)
        }

        let result = await AccountRemoval(environment: machine.environment).remove(account, trasher: FakeTrash())
        _ = await refresh()

        #expect(result.offersRemovalWithoutSignOut)
        #expect(closedDuringSignOut.values == [true])
        #expect(refreshedHomes == [a])
    }

    @Test func aRemovalWithoutSignOutClosesTheHomeOnlyWhileItRuns() async throws {
        makeExpiringCodex(".codex-a")
        let a = machine.path(".codex-a")
        let account = try await account(".codex-a")
        let trash = ProbingTrash { RenewalGate.shared.isClosed(a) }

        let result = AccountRemoval(environment: machine.environment).removeWithoutSignOut(account, trasher: trash)

        #expect(result == .removed)
        #expect(trash.seen.values == [true])
        #expect(!RenewalGate.shared.isClosed(a))
    }
}

/// Plays a Claude Code that keeps running, drawing nothing, until `release`.
private final class HeldTerminal: TerminalLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var started = 0
    private var live = 0
    private var released = false

    var starts: Int { lock.withLock { started } }
    var isRunning: Bool { lock.withLock { live > 0 } }
    var isReleased: Bool { lock.withLock { released } }

    func release() { lock.withLock { released = true } }

    func start(_ request: TerminalRequest) throws -> any TerminalSession {
        lock.withLock {
            started += 1
            live += 1
        }
        return Session(owner: self)
    }

    fileprivate func stopped() { lock.withLock { live -= 1 } }

    final class Session: TerminalSession, @unchecked Sendable {
        let owner: HeldTerminal
        private let lock = NSLock()
        private var stopped = false

        init(owner: HeldTerminal) { self.owner = owner }

        func read(waiting seconds: Double) async -> TerminalRead {
            while !owner.isReleased { try? await Task.sleep(nanoseconds: 5_000_000) }
            return .exited
        }

        func write(_ data: Data) async {}

        func stop(grace: Double) async -> Bool {
            let first = lock.withLock { () -> Bool in
                defer { stopped = true }
                return !stopped
            }
            if first { owner.stopped() }
            return true
        }

        func groupHasEnded() async -> Bool { true }
    }
}

/// The fake token server's answer held back until `release`; every other
/// request goes straight to `http`.
private final class HeldTokenServer: HTTPTransport, @unchecked Sendable {
    let http: FakeHTTP
    let url: String
    private let lock = NSLock()
    private var out = 0
    private var released = false

    init(_ http: FakeHTTP, url: String) {
        self.http = http
        self.url = url
    }

    var isOut: Bool { lock.withLock { out > 0 } }
    func release() { lock.withLock { released = true } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard request.url.absoluteString == url else { return try await http.send(request) }
        lock.withLock { out += 1 }
        defer { lock.withLock { out -= 1 } }
        while !lock.withLock({ released }) { try? await Task.sleep(nanoseconds: 5_000_000) }
        return try await http.send(request)
    }
}

/// Each stop takes as long as the live terminal's can: `grace` after the
/// polite signal and again after the kill, each overrun by one 0.1 s read.
private struct SlowStopTerminal: TerminalLauncher {
    let inner: any TerminalLauncher
    let clock: FakeClock

    init(_ inner: any TerminalLauncher, clock: FakeClock) {
        self.inner = inner
        self.clock = clock
    }

    func start(_ request: TerminalRequest) throws -> any TerminalSession {
        Session(inner: try inner.start(request), clock: clock)
    }

    struct Session: TerminalSession {
        let inner: any TerminalSession
        let clock: FakeClock

        func read(waiting seconds: Double) async -> TerminalRead { await inner.read(waiting: seconds) }
        func write(_ data: Data) async { await inner.write(data) }
        func stop(grace: Double) async -> Bool {
            clock.advance(by: 2 * (grace + 0.1))
            return await inner.stop(grace: grace)
        }
        func groupHasEnded() async -> Bool { await inner.groupHasEnded() }
    }
}

/// A read begun while `slow` holds for the clock's uptime takes as long as
/// the live read can: its whole limit, as when a Keychain prompt holds it,
/// then the runner's stop of `security`.
private struct SlowKeychain: KeychainReader {
    let inner: any KeychainReader
    let clock: FakeClock
    let slow: @Sendable (Double) -> Bool

    init(_ inner: any KeychainReader, clock: FakeClock, slow: @escaping @Sendable (Double) -> Bool) {
        self.inner = inner
        self.clock = clock
        self.slow = slow
    }

    func readGenericPassword(service: String) async -> KeychainRead {
        if slow(clock.uptime()) { clock.advance(by: SecurityCLIKeychain.readTimeout + FoundationProcessRunner.killGrace + FoundationProcessRunner.killWait) }
        return await inner.readGenericPassword(service: service)
    }
}

/// A Trash that moves nothing and asks `probe` as each folder would go.
private final class ProbingTrash: FolderTrash, @unchecked Sendable {
    let probe: @Sendable () -> Bool
    let seen = Recorded<Bool>()

    init(probe: @escaping @Sendable () -> Bool) { self.probe = probe }

    func trashItem(atPath path: String) throws { seen.append(probe()) }
}

private final class Recorded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Value] = []

    var values: [Value] { lock.withLock { all } }
    func append(_ value: Value) { lock.withLock { all.append(value) } }
}
