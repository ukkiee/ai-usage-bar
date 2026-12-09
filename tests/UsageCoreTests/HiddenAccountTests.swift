import Foundation
import Testing
@testable import UsageCore

/// A Hidden Account (spec 4.2, AC-4): no limit request while hidden, read at
/// once when shown again, and still counted in the token ledger.
@Suite(.timeLimit(.minutes(1))) struct HiddenAccountTests {
    let machine = FakeMachine()

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeClaudeAccount(".claude-sub", token: "sub")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "sub", body: MultiAccountTests.claudeWeekly(92))
        machine.http.reply(to: Codex.usageURL, bearer: "cx", body: Fixture.capturedBody("codex-usage-1.json"))
    }

    var store: SettingsStore { SettingsStore(environment: machine.environment) }

    func requests(bearer token: String) -> Int {
        machine.http.requests.filter { $0.headers["Authorization"] == "Bearer " + token }.count
    }

    /// Requests with this bearer other than Codex's list, which a refresh
    /// also reads (reset-highlight spec 4.4): the reads of limits and logins.
    func limitReads(bearer token: String) -> Int {
        machine.http.requests.filter { $0.headers["Authorization"] == "Bearer " + token && $0.url.absoluteString != Credits.codexList }.count
    }

    func hide(_ folder: String, _ hidden: Bool = true) throws {
        try store.update { $0.accounts[machine.path(folder), default: AccountSettings()].isHidden = hidden }
    }

    @Test func aHiddenAccountsLimitsAreNotAskedFor() async throws {
        try hide(".claude-sub")

        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(requests(bearer: "sub") == 0)
        #expect(requests(bearer: "main") == 1)
        #expect(limitReads(bearer: "cx") == 1)
        #expect(snapshot.accounts[1].reading == nil)
    }

    /// Shown again: the same refresh as the panel's button runs at once, so
    /// every shown Account is read, each on the login its folder holds now.
    @Test func showingAnAccountAgainRefreshesAtOnce() async throws {
        try hide(".claude-sub")
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let before = machine.http.requestCount

        try hide(".claude-sub", false)
        let snapshot = await engine.settingsChanged()

        #expect(requests(bearer: "sub") == 1)
        #expect(requests(bearer: "main") == 2)
        #expect(limitReads(bearer: "cx") == 2)
        #expect(machine.http.requests.dropFirst(before).filter { $0.url.absoluteString != Credits.codexList }.count == 3)
        #expect(!snapshot.accounts[1].isHidden)
        #expect(MenuBarModel(snapshot: snapshot, now: FakeMachine.sampleMoment).items.map(\.text) == ["69%", "8%", "0%"])
    }

    @Test func hidingAnAccountTakesItOutAtOnceWithoutARequest() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let before = machine.http.requestCount

        try hide(".codex")
        let snapshot = await engine.settingsChanged()

        #expect(machine.http.requestCount == before)
        #expect(MenuBarModel(snapshot: snapshot, now: FakeMachine.sampleMoment).items.map(\.text) == ["69%", "8%"])
        #expect(PanelModel(snapshot: snapshot, now: FakeMachine.sampleMoment, timeZone: machine.environment.timeZone).accounts.map(\.name) == ["claude", "claude-sub"])
    }

    /// Shown while a refresh runs (that refresh already skipped it): it is read
    /// as that refresh ends, and the refresh does not hide it again.
    @Test func anAccountShownDuringARefreshIsReadWhenItEnds() async throws {
        try hide(".claude-sub")
        let engine = UsageEngine(environment: machine.environment)
        machine.http.holdReplies()
        async let refreshing = engine.refresh()
        try await machine.waitUntil("both shown Accounts' requests are out") { machine.http.heldCount == 2 }

        try hide(".claude-sub", false)
        let during = await engine.settingsChanged()
        #expect(!during.accounts[1].isHidden)
        machine.http.releaseReplies()
        let snapshot = await refreshing

        #expect(requests(bearer: "sub") == 1)
        #expect(!snapshot.accounts[1].isHidden)
        #expect(snapshot.accounts[1].reading != nil)
    }

    /// A second Account shown while the refresh for the first one runs is read
    /// too, by one more refresh as that one ends.
    @Test func anAccountShownWhileAnotherIsBeingReadIsReadToo() async throws {
        try hide(".claude-sub")
        try hide(".codex")
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()

        machine.http.holdReplies()
        try hide(".claude-sub", false)
        async let first = engine.settingsChanged()
        try await machine.waitUntil("the refresh's requests are out") { machine.http.heldCount == 2 }
        try hide(".codex", false)
        _ = await engine.settingsChanged()
        machine.http.releaseReplies()
        _ = await first
        let snapshot = await engine.snapshot

        // The second refresh reads every shown Account again.
        #expect(requests(bearer: "sub") == 2)
        #expect(limitReads(bearer: "cx") == 1)
        #expect(snapshot.accounts.map { $0.reading != nil } == [true, true, true])
    }

    @Test func aNameOrBadgeChangedInTheSettingsShowsWithoutARequest() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let before = machine.http.requestCount

        try store.update { $0.accounts[machine.path(".claude-sub"), default: AccountSettings()].name = "work" }
        try store.update { $0.accounts[machine.path(".codex"), default: AccountSettings()].badge = "x" }
        let snapshot = await engine.settingsChanged()

        #expect(machine.http.requestCount == before)
        #expect(snapshot.accounts.map(\.name) == ["claude", "work", "codex"])
        #expect(snapshot.accounts.map(\.badge) == [nil, "S", "X"])
        #expect(snapshot.accounts[1].reading != nil)
    }

    @Test func aDraggedOrderShowsWithoutARequestAndHoldsAfterARestart() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let ids = await engine.refresh().accounts.map(\.id)
        let before = machine.http.requestCount

        try store.update { $0.moveAccounts(ids, fromOffsets: [2], toOffset: 0) }
        let snapshot = await engine.settingsChanged()

        #expect(machine.http.requestCount == before)
        #expect(snapshot.accounts.map(\.name) == ["codex", "claude", "claude-sub"])
        #expect(await UsageEngine(environment: machine.environment).restore().accounts.map(\.name) == ["codex", "claude", "claude-sub"])
    }
}
