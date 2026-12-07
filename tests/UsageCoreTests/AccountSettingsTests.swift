import Foundation
import Testing
@testable import UsageCore

/// Names, badges and order: what they start as (AC-3, AC-4 defaults) and what the
/// settings store keeps of the user's changes.
@Suite struct AccountSettingsTests {
    let machine = FakeMachine()

    func makeTheMeasuredFour() {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeCodexAccount(".codex")
        machine.makeCodexAccount(".codex-work")
    }

    var store: SettingsStore { SettingsStore(environment: machine.environment) }

    func names() async -> [String] { await machine.restore().accounts.map(\.name) }

    // MARK: Defaults

    @Test func theDefaultAccountsWearNoBadgeAndTheOthersTheFirstLetterOfTheirName() async {
        makeTheMeasuredFour()

        let accounts = await machine.restore().accounts

        #expect(accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
        #expect(accounts.map(\.badge) == [nil, "S", nil, "W"])
    }

    @Test func theFirstOrderIsClaudeDefaultThenClaudeByNameThenTheSameForCodex() async {
        for folder in [".codex-work", ".claude-zed", ".codex", ".claude-sub", ".codex-alpha"] {
            folder.hasPrefix(".claude") ? machine.makeClaudeAccount(folder) : machine.makeCodexAccount(folder)
        }
        machine.makeClaudeAccount(".claude")

        #expect(await names() == ["claude", "claude-sub", "claude-zed", "codex", "codex-alpha", "codex-work"])
    }

    /// By name both would land first in their group; a newcomer goes last instead.
    @Test func anAccountFoundLaterJoinsTheEndOfItsProvidersGroup() async {
        makeTheMeasuredFour()
        _ = await names()

        machine.makeClaudeAccount(".claude-aaa")
        machine.makeCodexAccount(".codex-aaa")

        #expect(await names() == ["claude", "claude-sub", "claude-aaa", "codex", "codex-work", "codex-aaa"])
    }

    @Test func aSavedOrderHoldsAfterARestartAndANewcomerFollowsTheLastOfItsProvider() async throws {
        makeTheMeasuredFour()
        try store.save(AppSettings(order: [".codex-work", ".claude-sub", ".codex", ".claude"].map(machine.path)))
        #expect(await names() == ["codex-work", "claude-sub", "codex", "claude"])

        machine.makeClaudeAccount(".claude-new")

        #expect(await names() == ["codex-work", "claude-sub", "codex", "claude", "claude-new"])
        #expect(store.load().order == [".codex-work", ".claude-sub", ".codex", ".claude", ".claude-new"].map(machine.path))
    }

    // MARK: The user's changes

    @Test func aNewNameLeavesTheBadgeAsItWas() async throws {
        makeTheMeasuredFour()
        try store.save(AppSettings(accounts: [machine.path(".claude-sub"): AccountSettings(name: "work")]))

        let sub = await machine.restore().accounts[1]

        #expect(sub.name == "work")
        #expect(sub.badge == "S")
    }

    @Test func anEmptyNameFallsBackToTheFolderName() async throws {
        makeTheMeasuredFour()
        try store.save(AppSettings(accounts: [machine.path(".claude-sub"): AccountSettings(name: "  ")]))

        #expect(await machine.restore().accounts[1].name == "claude-sub")
    }

    @Test(arguments: [("", nil), ("q", "Q"), ("xyz", "X")] as [(String, String?)])
    func aBadgeTheUserSetIsOneCapitalLetterOrNone(typed: String, shown: String?) async throws {
        makeTheMeasuredFour()
        try store.save(AppSettings(accounts: [machine.path(".codex-work"): AccountSettings(badge: typed)]))

        #expect(await machine.restore().accounts[3].badge == shown)
    }

    @Test func aHiddenAccountIsMarkedHidden() async throws {
        makeTheMeasuredFour()
        try store.save(AppSettings(accounts: [machine.path(".codex"): AccountSettings(isHidden: true)]))

        #expect(await machine.restore().accounts.map(\.isHidden) == [false, false, true, false])
    }

    // MARK: The store

    @Test func whatIsSavedReadsBackTheSame() throws {
        let settings = AppSettings(
            accounts: ["/a": AccountSettings(name: "one", badge: "", isHidden: true), "/b": AccountSettings(badge: "B")],
            order: ["/b", "/a"]
        )

        try store.save(settings)

        #expect(store.load() == settings)
    }

    /// A file that lacks some fields loads, with those fields at their defaults.
    @Test func fieldsMissingFromTheFileAreDefaults() throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(#"{"accounts": {"/a": {"name": "one"}}}"#.utf8).write(to: URL(fileURLWithPath: store.path))

        let loaded = store.load()

        #expect(loaded.accounts["/a"] == AccountSettings(name: "one"))
        #expect(loaded.accounts["/a"]?.isHidden == false)
        #expect(loaded.accounts["/a"]?.badge == nil)
        #expect(loaded.order == [])
    }

    /// A file that is JSON but holds one field of the wrong type keeps the rest
    /// (`BrokenStateFileTests`); only one that is no JSON object is set aside.
    @Test(arguments: ["{ not json", "[]"])
    func aFileThatIsNotSettingsIsSetAsideAndReadsAsTheDefaults(contents: String) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: URL(fileURLWithPath: store.path))

        #expect(store.load() == AppSettings())
        #expect(machine.log.text.contains("settings"))
        #expect(FileManager.default.contents(atPath: store.setAsidePath) == Data(contents.utf8))
    }

    @Test func theSettingsLiveInTheAppStateFolder() {
        #expect(store.path == machine.state + "/settings.json")
    }
}
