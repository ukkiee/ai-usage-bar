import Foundation
import Testing
@testable import UsageCore

/// Edge cases across homes, readings and the menu bar: linked and renamed homes,
/// failed reads, Resets that cannot be believed, the other Provider's stored
/// reading, and which Window sets the menu-bar number.
@Suite struct HomeAndReadingEdgeCaseTests {
    static let t0 = FakeMachine.sampleMoment
    static let hour: Double = 3600
    static let day: Double = 86_400
    let machine = FakeMachine()

    /// The Keychain item is hashed from the path Claude Code was started with, so
    /// a home reached through a link keeps the link's path.
    @Test func aLinkedClaudeHomeIsReadUnderTheItemNamedAfterTheLinksPath() async {
        let real = machine.root + "/real"
        try! FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
        machine.symlink(".claude-sub", to: real)
        let service = ClaudeKeychainService.name(home: machine.path(".claude-sub"), homeDirectory: machine.home)
        machine.keychainCredential(Claude.oauth(token: "linked", expiresAtMs: 4_000_000_000_000), service: service)
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))

        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(snapshot.accounts.map(\.home) == [machine.path(".claude-sub")])
        #expect(machine.keychain.servicesRead == [service])
        #expect(machine.http.requests.map { $0.headers["Authorization"] } == ["Bearer linked"])
    }

    /// Renaming the Default Account changes what it is called, not which login is read.
    @Test func aNameTheUserGaveLeavesTheKeychainItemAlone() async throws {
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth(token: "main", expiresAtMs: 4_000_000_000_000))
        machine.makeKeychainClaudeAccount(".claude-sub", token: "sub")
        try SettingsStore(environment: machine.environment).save(AppSettings(accounts: [
            machine.claudeHome: AccountSettings(name: "personal"),
            machine.path(".claude-sub"): AccountSettings(name: "work"),
        ]))
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))

        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(snapshot.accounts.map(\.name) == ["personal", "work"])
        #expect(Set(machine.keychain.servicesRead) == [
            "Claude Code-credentials",
            ClaudeKeychainService.name(home: machine.path(".claude-sub"), homeDirectory: machine.home),
        ])
        #expect(Set(machine.http.requests.compactMap { $0.headers["Authorization"] }) == ["Bearer main", "Bearer sub"])
    }

    @Test func aFailedReadKeepsTheAccountsNameAndItsLastReading() async {
        machine.makeCodexAccount(".codex-work", token: "work")
        let engine = UsageEngine(environment: machine.environment)
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let first = await engine.refresh().accounts.first?.reading

        machine.http.reply(to: Codex.usageURL, .error(.unreachable("offline")))
        let failed = await engine.refresh().accounts.first

        #expect(failed?.name == "codex-work")
        #expect(failed?.reading == first)
        #expect(failed?.problem == .connectionFailed)
    }

    /// The Session Window's Reset passes during an outage; the Weekly one does not.
    @Test func aCodexReadingThatCouldNotBeReplacedDecaysWindowByWindow() async {
        machine.makeCodexAccount(".codex")
        let engine = UsageEngine(environment: machine.environment)
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(
            primary: CodexUsageTests.window(used: 47, seconds: 18_000, resetAt: Self.t0.timeIntervalSince1970 + 2 * Self.hour),
            secondary: CodexUsageTests.window(used: 13)
        )))
        _ = await engine.refresh()

        machine.clock.set(Self.t0.addingTimeInterval(3 * Self.hour))
        machine.http.reply(to: Codex.usageURL, .error(.unreachable("offline")))
        let stale = await engine.refresh().accounts.first?.reading
        let shown = stale.map { ReadingRules.decayed($0, at: machine.clock.now()) }

        #expect(shown?.window("session")?.used == 0)
        #expect(shown?.window("weekly")?.used == 13)
    }

    /// A Reset we could not believe is never written down, so a later outage
    /// cannot read the Window as fully left.
    @Test func aDiscardedCodexResetIsNeverStoredAndTheWindowNeverDecays() async {
        machine.makeCodexAccount(".codex")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(
            primary: CodexUsageTests.window(used: 47, seconds: 18_000, resetAt: (Self.t0.timeIntervalSince1970 + Self.hour) * 1000)
        )))
        _ = await UsageEngine(environment: machine.environment).refresh()

        machine.clock.set(Self.t0.addingTimeInterval(10 * Self.day))
        let restored = await UsageEngine(environment: machine.environment).restore().accounts.first?.reading

        #expect(restored?.window("session")?.resetsAt == nil)
        #expect(restored.map { ReadingRules.decayed($0, at: machine.clock.now()) }?.window("session")?.used == 47)
    }

    /// A Model-Scoped Window limits one model only, so even nearly spent it never
    /// sets the menu-bar number; the Weekly share left does.
    @Test func aModelScopedWindowNeverSetsTheMenuBarNumber() async {
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth(expiresAtMs: 4_000_000_000_000))
        machine.http.reply(to: Claude.usageURL, body: Fixture.body(["limits": [
            ClaudeResponseTests.limit("session", 18, ClaudeResponseTests.sessionReset),
            ClaudeResponseTests.limit("weekly_all", 39, "2026-12-04T09:00:00Z"),
            ClaudeResponseTests.limit("weekly_scoped", 95, "2026-12-04T09:00:00Z", model: "Fable"),
        ]]))

        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(snapshot.accounts.first?.reading?.windows.map(\.used) == [18, 39, 95])
        #expect(MenuBarModel(snapshot: snapshot, now: Self.t0).items.map(\.text) == ["61%"])
    }

    /// A stored reading from the other Provider is not this Account's.
    @Test func aStoredReadingOfTheOtherProviderIsNotDrawn() async throws {
        machine.makeCodexAccount(".codex")
        let wrong = UsageReading(provider: .claude, plan: "Max 20x", windows: [UsageWindow(id: "weekly", used: 39)], capturedAt: Self.t0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        struct Stored: Encodable { var version = 1; var accounts: [String: UsageReading] }
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try encoder.encode(Stored(accounts: [machine.path(".codex"): wrong])).write(to: URL(fileURLWithPath: machine.state + "/readings.json"))

        let restored = await UsageEngine(environment: machine.environment).restore()

        #expect(restored.accounts.first?.reading == nil)
        #expect(MenuBarModel(snapshot: restored, now: Self.t0).items.map(\.text) == ["–"])
    }

    @Test(arguments: ["codex-usage-1.json", "codex-usage-2.json"])
    func bothMeasuredCodexAnswersReadTheSame(sample: String) async {
        machine.makeCodexAccount(".codex")
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody(sample))

        let account = await UsageEngine(environment: machine.environment).refresh().accounts.first

        #expect(account?.reading?.windows.map(\.id) == ["weekly"])
        #expect(account?.reading?.window("weekly")?.used == 100)
        #expect(account?.reading?.plan == "Pro 100")
        #expect(account?.resetCredits == 1)
    }
}
