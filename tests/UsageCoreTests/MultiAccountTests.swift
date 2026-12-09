import Foundation
import Testing
@testable import UsageCore

/// Several Accounts side by side: the Menu-Bar Item (AC-12 several-account part)
/// and one slow Account among them (AC-31).
@Suite(.timeLimit(.minutes(1))) struct MultiAccountTests {
    static let t0 = FakeMachine.sampleMoment
    let machine = FakeMachine()

    static func claudeWeekly(_ used: Double) -> Data {
        Fixture.body(["limits": [ClaudeResponseTests.limit("weekly_all", used, "2026-12-06T19:00:00Z")]])
    }

    static func codexWeekly(_ used: Double) -> Data {
        Fixture.body(CodexUsageTests.answer(primary: CodexUsageTests.window(used: used)))
    }

    /// The four logins of this Mac, each answering with its own share.
    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeClaudeAccount(".claude-sub", token: "sub")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.makeCodexAccount(".codex-work", token: "work")
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "sub", body: Self.claudeWeekly(92))
        machine.http.reply(to: Codex.usageURL, bearer: "cx", body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Codex.usageURL, bearer: "work", body: Self.codexWeekly(40))
    }

    func menuBar(_ snapshot: Snapshot) -> MenuBarModel { MenuBarModel(snapshot: snapshot, now: Self.t0) }

    func refreshed() async -> MenuBarModel {
        menuBar(await UsageEngine(environment: machine.environment).refresh())
    }

    var store: SettingsStore { SettingsStore(environment: machine.environment) }

    // MARK: The Menu-Bar Item

    @Test func everyAccountShowsItsLogoBadgeAndWeeklyShareLeftInTheFirstOrder() async {
        let bar = await refreshed()

        #expect(bar.items.map(\.provider) == [.claude, .claude, .codex, .codex])
        #expect(bar.items.map(\.badge) == [nil, "S", nil, "W"])
        #expect(bar.items.map(\.text) == ["69%", "8%", "0%", "60%"])
        #expect(bar.items.map(\.tone) == [.level(.green), .level(.red), .level(.red), .level(.green)])
        #expect(!bar.showsAppIcon)
    }

    @Test func theItemFollowsTheUsersOrder() async throws {
        try store.save(AppSettings(order: [".codex-work", ".claude", ".codex", ".claude-sub"].map(machine.path)))

        #expect(await refreshed().items.map(\.text) == ["60%", "69%", "0%", "8%"])
    }

    @Test func aHiddenAccountIsLeftOutOfTheItem() async throws {
        try store.save(AppSettings(accounts: [machine.path(".claude-sub"): AccountSettings(isHidden: true)]))

        let bar = await refreshed()

        #expect(bar.items.map(\.badge) == [nil, nil, "W"])
        #expect(bar.items.map(\.text) == ["69%", "0%", "60%"])
    }

    @Test func withEveryAccountHiddenTheAppIconStandsAlone() async throws {
        let hidden = AccountSettings(isHidden: true)
        try store.save(AppSettings(accounts: Dictionary(uniqueKeysWithValues: [".claude", ".claude-sub", ".codex", ".codex-work"].map { (machine.path($0), hidden) })))

        let bar = await refreshed()

        #expect(bar.items.isEmpty)
        #expect(bar.showsAppIcon)
    }

    @Test func aBadgeTheUserTypedInLowerCaseIsDrawnAsACapital() async throws {
        try store.save(AppSettings(accounts: [machine.path(".codex"): AccountSettings(badge: "p")]))

        #expect(await refreshed().items.map(\.badge) == [nil, "S", "P", "W"])
    }

    @Test func beforeTheFirstReadingEveryAccountShowsADash() async {
        let bar = menuBar(await UsageEngine(environment: machine.environment).restore())

        #expect(bar.items.map(\.text) == ["–", "–", "–", "–"])
        #expect(bar.items.map(\.badge) == [nil, "S", nil, "W"])
    }

    // MARK: One slow Account (AC-31)

    /// The other three are asked while the slow one is still waiting, and keep
    /// their values once its 15 seconds run out. The slow one is first in order,
    /// so reading one Account after another could not ask the rest in time.
    /// A limit longer than 15 seconds leaves the slow request asleep after the
    /// clock moves 15; the bounded wait then wakes it and the test fails.
    @Test func anAccountWhoseRequestPassesFifteenSecondsFailsAloneAndTheOthersRead() async throws {
        machine.http.reply(to: Claude.usageURL, bearer: "main", .stall(machine.clock))
        let engine = UsageEngine(environment: machine.environment)

        let refreshing = Task { await engine.refresh() }
        try await machine.waitUntil("all four are asked and the slow one waits") { machine.http.requestCount == 4 && machine.clock.sleeperCount == 1 }
        machine.clock.advance(by: 15)
        let snapshot = try await machine.finish(refreshing, "the refresh ends once 15 seconds have passed")

        #expect(snapshot.accounts.map(\.problem) == [.connectionFailed, nil, nil, nil])
        #expect(menuBar(snapshot).items.map(\.text) == ["–", "8%", "0%", "60%"])
        // Codex's list, which the refresh also reads (reset-highlight spec 4.4), is left out.
        #expect(machine.http.requests.filter { $0.url.absoluteString != Credits.codexList }.map(\.timeout) == [15, 15, 15, 15])
    }
}
