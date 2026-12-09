import Foundation
import Testing
@testable import UsageCore

/// How a refresh, a change in the settings and a read of one Account share the
/// engine's Accounts and logins when they overlap: no request for a Hidden
/// Account (AC-4), never a used login (spec 4.3, AC-7), every change seen by
/// the app at once (AC-20), and no refresh dropped (AC-31).
@Suite(.timeLimit(.minutes(1))) struct EngineStateTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }
    var store: SettingsStore { SettingsStore(environment: machine.environment) }

    func hide(_ folder: String, _ hidden: Bool = true) throws {
        try store.update { $0.accounts[machine.path(folder), default: AccountSettings()].isHidden = hidden }
    }

    func requests(bearer token: String) -> Int {
        machine.http.requests.filter { $0.headers["Authorization"] == "Bearer " + token }.count
    }

    /// Requests with this bearer other than Codex's list, which a refresh
    /// also reads (reset-highlight spec 4.4): the reads of limits and logins.
    func limitReads(bearer token: String) -> Int {
        machine.http.requests.filter { $0.headers["Authorization"] == "Bearer " + token && $0.url.absoluteString != Credits.codexList }.count
    }

    func requests(to url: String) -> Int {
        machine.http.requests.filter { $0.url.absoluteString == url }.count
    }

    func account(_ snapshot: Snapshot?, _ folder: String) -> AccountSnapshot? {
        snapshot?.accounts.first { $0.id == machine.path(folder) }
    }

    func footer(_ snapshot: Snapshot?) -> PanelFooter? {
        snapshot.map { PanelModel(snapshot: $0, now: machine.clock.now(), timeZone: machine.environment.timeZone).footer }
    }

    /// `claude` installed where the engine looks first.
    func installClaude() {
        let folder = machine.home + "/.local/bin"
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder + "/claude", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    }

    /// Claude Code, when started for `folder`, writes a login with `token` into its file store.
    func claudeCodeRenews(_ folder: String, to token: String) {
        let renewed = Fixture.body(["claudeAiOauth": Claude.oauth(token: token, refreshToken: token + "-refresh", expiresAtMs: (now + 8 * 3600) * 1000)])
        let path = machine.path(folder) + "/.credentials.json"
        machine.terminal.renew = { try! renewed.write(to: URL(fileURLWithPath: path)) }
    }

    func hideAndShowAgain(_ folder: String, on engine: UsageEngine) async throws -> Snapshot {
        try hide(folder)
        _ = await engine.settingsChanged()
        try hide(folder, false)
        return await engine.settingsChanged()
    }

    // MARK: The login a refresh renewed is the one used next

    @Test func anAccountShownAgainAfterItsCodexTokenWasRotatedUsesTheNewLogin() async throws {
        let old = Codex.jwt(exp: now + 60, tag: "old")
        let new = Codex.jwt(exp: now + 8 * 3600, tag: "new")
        machine.makeCodexAccount(".codex", token: old, refreshToken: "old-refresh")
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": new, "refresh_token": "new-refresh", "id_token": "new-id"]))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()

        let snapshot = try await hideAndShowAgain(".codex", on: engine)

        #expect(requests(to: Self.tokenURL) == 1)
        #expect(requests(bearer: old) == 0)
        #expect(limitReads(bearer: new) == 2)
        #expect(account(snapshot, ".codex")?.problem == nil)
    }

    @Test func anAccountShownAgainAfterClaudeCodeRenewedItsExpiredLoginUsesTheRenewedOne() async throws {
        machine.makeClaudeAccount(".claude", token: "old", expiresAtMs: (now - 60) * 1000)
        claudeCodeRenews(".claude", to: "new")
        installClaude()
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()

        let snapshot = try await hideAndShowAgain(".claude", on: engine)

        #expect(machine.terminal.requests.count == 1)
        #expect(requests(bearer: "new") == 2)
        #expect(account(snapshot, ".claude")?.problem == nil)
    }

    @Test func anAccountShownAgainAfterARefusedLoginWasRenewedUsesTheRenewedOne() async throws {
        machine.makeClaudeAccount(".claude", token: "refused")
        claudeCodeRenews(".claude", to: "new")
        installClaude()
        machine.http.reply(to: Claude.usageURL, bearer: "refused", status: 401, body: Data())
        machine.http.reply(to: Claude.usageURL, bearer: "new", body: Fixture.capturedBody("claude-usage-1.json"))
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()

        let snapshot = try await hideAndShowAgain(".claude", on: engine)

        #expect(machine.terminal.requests.count == 1)
        #expect(requests(bearer: "refused") == 1)
        #expect(requests(bearer: "new") == 2)
        #expect(account(snapshot, ".claude")?.problem == nil)
    }

    // MARK: Hidden in the middle of a refresh

    @Test func anAccountHiddenWhileItsLimitsAreAskedForGetsNoDelegatedRefreshAndNoSecondRead() async throws {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeClaudeAccount(".claude-sub", token: "sub")
        claudeCodeRenews(".claude-sub", to: "sub-new")
        installClaude()
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "sub", status: 401, body: Data())
        machine.http.reply(to: Claude.usageURL, bearer: "sub-new", body: MultiAccountTests.claudeWeekly(92))
        let engine = UsageEngine(environment: machine.environment)
        machine.http.holdReplies()

        let refreshing = Task { await engine.refresh() }
        try await machine.waitUntil("both limit requests are out") { machine.http.heldCount == 2 }
        try hide(".claude-sub")
        _ = await engine.settingsChanged()
        machine.http.releaseReplies()
        let snapshot = try await machine.finish(refreshing, "the refresh ends")

        #expect(machine.terminal.requests.isEmpty)
        #expect(DelegatedRefreshAttempts(environment: machine.environment).last(home: machine.path(".claude-sub")) == nil)
        #expect(requests(bearer: "sub") == 1)
        #expect(requests(bearer: "sub-new") == 0)
        #expect(account(snapshot, ".claude-sub")?.isHidden == true)
    }

    @Test func anAccountHiddenWhileItsCodexTokenIsRefreshedIsNotReadAfterwards() async throws {
        machine.makeCodexAccount(".codex", token: Codex.jwt(exp: now + 60, tag: "old"), refreshToken: "old-refresh")
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": Codex.jwt(exp: now + 8 * 3600, tag: "new"), "refresh_token": "new-refresh"]))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: machine.environment)
        machine.http.holdReplies()

        let refreshing = Task { await engine.refresh() }
        try await machine.waitUntil("the token request is out") { machine.http.heldCount == 1 }
        try hide(".codex")
        _ = await engine.settingsChanged()
        machine.http.releaseReplies()
        let snapshot = try await machine.finish(refreshing, "the refresh ends")

        #expect(requests(to: Codex.usageURL) == 0)
        #expect(account(snapshot, ".codex")?.isHidden == true)
    }

    @Test func anAccountHiddenAndShownAgainWhileItIsReadIsReadOnce() async throws {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeClaudeAccount(".claude-sub", token: "sub")
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "sub", body: MultiAccountTests.claudeWeekly(92))
        let engine = UsageEngine(environment: machine.environment)
        machine.http.holdReplies()

        let refreshing = Task { await engine.refresh() }
        try await machine.waitUntil("both limit requests are out") { machine.http.heldCount == 2 }
        _ = try await hideAndShowAgain(".claude-sub", on: engine)
        machine.http.releaseReplies()
        let snapshot = try await machine.finish(refreshing, "the refresh ends")

        #expect(requests(bearer: "sub") == 1)
        #expect(account(snapshot, ".claude-sub")?.isHidden == false)
        #expect(account(snapshot, ".claude-sub")?.reading != nil)
    }

    // MARK: What the app is told

    func twoClaudeAccounts(subHidden: Bool) throws {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeClaudeAccount(".claude-sub", token: "sub")
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "sub", body: MultiAccountTests.claudeWeekly(92))
        if subHidden { try hide(".claude-sub") }
    }

    /// The first read of the logs ends after the refresh and is passed on by
    /// itself; waiting for it keeps that late snapshot out of what follows.
    func appHasTheTokenLedger(_ seen: SnapshotLog, _ engine: UsageEngine) async throws {
        _ = await engine.waitForTokenLedger()
        try await machine.waitUntil("the app has the token ledger") { seen.last?.tokenLedger != nil && seen.last?.isRefreshing == false }
    }

    @Test func aChangeInTheSettingsReachesTheAppWithoutARefresh() async throws {
        try twoClaudeAccounts(subHidden: false)
        let seen = SnapshotLog()
        let engine = UsageEngine(environment: machine.environment)
        let scheduler = RefreshScheduler(engine: engine, clock: machine.clock) { seen.append($0) }
        await scheduler.refreshNow()
        try await appHasTheTokenLedger(seen, engine)

        try hide(".claude-sub")
        _ = await engine.settingsChanged()

        try await machine.waitUntil("the app sees the account hidden") { account(seen.last, ".claude-sub")?.isHidden == true }
        #expect(seen.last?.isRefreshing == false)
        withExtendedLifetime(scheduler) {}
    }

    @Test func anAccountShownAgainShowsAtOnceAndTheFooterTurnsUntilItIsRead() async throws {
        try twoClaudeAccounts(subHidden: true)
        let seen = SnapshotLog()
        let engine = UsageEngine(environment: machine.environment)
        let scheduler = RefreshScheduler(engine: engine, clock: machine.clock) { seen.append($0) }
        await scheduler.refreshNow()
        try await appHasTheTokenLedger(seen, engine)
        machine.http.holdReplies()

        try hide(".claude-sub", false)
        let reading = Task { await engine.settingsChanged() }
        try await machine.waitUntil("the app sees the account shown while it is read") {
            account(seen.last, ".claude-sub")?.isHidden == false && seen.last?.isRefreshing == true
        }
        let during = footer(seen.last)
        machine.http.releaseReplies()
        _ = try await machine.finish(reading, "the read ends")
        try await machine.waitUntil("the app sees the read end") {
            seen.last?.isRefreshing == false && account(seen.last, ".claude-sub")?.reading != nil
        }

        #expect(during?.status == "갱신 중…")
        #expect(during?.isRefreshing == true)
        #expect(footer(seen.last)?.status == "방금 갱신")
        #expect(footer(seen.last)?.isRefreshing == false)
        #expect(requests(bearer: "sub") == 1)
        withExtendedLifetime(scheduler) {}
    }

    // MARK: No refresh dropped

    /// Showing an Account again runs a refresh, so a wake during it is a
    /// refresh asked for while one runs: it returns at once, as from the button.
    @Test func aWakeWhileAnAccountShownAgainIsReadJoinsThatRefresh() async throws {
        try twoClaudeAccounts(subHidden: true)
        let engine = UsageEngine(environment: machine.environment)
        let scheduler = RefreshScheduler(engine: engine, clock: machine.clock)
        await scheduler.refreshNow()
        machine.http.holdReplies()

        try hide(".claude-sub", false)
        let reading = Task { await engine.settingsChanged() }
        try await machine.waitUntil("the refresh's requests are out") { machine.http.heldCount == 2 }
        let woke = Task { await scheduler.systemDidWake() }
        _ = try await machine.finish(woke, "the wake returns while the refresh runs")
        let mainWhileReading = requests(bearer: "main")
        machine.http.releaseReplies()
        _ = try await machine.finish(reading, "the refresh ends")

        #expect(mainWhileReading == 2)
        #expect(requests(bearer: "main") == 2)
        #expect(requests(bearer: "sub") == 1)
    }

    // MARK: Before the first search for Accounts

    @Test func beforeTheFirstSearchForAccountsEndsThePanelDoesNotSayNoneWasFound() async {
        let engine = UsageEngine(environment: machine.environment)

        let before = PanelModel(snapshot: await engine.snapshot, now: machine.clock.now(), timeZone: machine.environment.timeZone)
        let after = PanelModel(snapshot: await engine.restore(), now: machine.clock.now(), timeZone: machine.environment.timeZone)

        #expect(before.emptyMessage == nil)
        #expect(before.emptyAction == nil)
        #expect(after.emptyMessage == "계정을 찾지 못했어요. 설정에서 계정을 추가하세요.")
    }
}
