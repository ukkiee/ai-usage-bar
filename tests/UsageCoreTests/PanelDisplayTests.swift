import Foundation
import Testing
@testable import UsageCore

/// The display settings (spec 4.15 "표시", AC-26): three switches, all on by
/// default, each taking its item out of every Account's block, kept in the
/// settings file across a restart. Session, Weekly and length Windows have no
/// switch and always show.
@Suite struct PanelDisplayTests {
    static let nine = PanelModelTests.nine

    /// Two Accounts with every item there is: Session, Weekly, a model's
    /// Window, a length Window, Reset Credits and an email.
    static func snapshot() -> Snapshot {
        var claude = PanelModelTests.account([
            UsageWindow(id: UsageWindow.sessionID, used: 10),
            UsageWindow(id: UsageWindow.weeklyID, used: 20),
            UsageWindow(id: UsageWindow.modelScopedID("fable"), label: "Fable", used: 0),
        ])
        claude.email = "me@example.com"
        var codex = PanelModelTests.account([
            UsageWindow(id: UsageWindow.weeklyID, used: 50),
            UsageWindow(id: "172800", label: "2일", used: 30),
        ], name: "codex", provider: .codex)
        codex.email = "cx@example.com"
        codex.resetCredits = 2
        let today = LedgerDay(nine, timeZone: TimeZone(identifier: "Asia/Seoul")!)
        let ledger = TokenLedger(today: today, rows: [
            LedgerKey(account: claude.id, day: today, model: "claude-opus-5-5"): TokenCounts(input: 10, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: 10),
        ])
        return Snapshot(accounts: [claude, codex], tokenLedger: ledger)
    }

    static func panel(_ display: PanelDisplay, snapshot: Snapshot = snapshot()) -> PanelModel {
        PanelModel(snapshot: snapshot, now: nine, timeZone: TimeZone(identifier: "Asia/Seoul")!, display: display)
    }

    static func off(_ item: WritableKeyPath<PanelDisplay, Bool>) -> PanelDisplay {
        var display = PanelDisplay()
        display[keyPath: item] = false
        return display
    }

    @Test func everyItemIsOnByDefault() {
        let panel = Self.panel(PanelDisplay())

        #expect(panel.accounts.map { $0.windows.map(\.name) } == [["5시간", "주간", "Fable"], ["주간", "2일"]])
        #expect(panel.accounts.map(\.email) == ["me@example.com", "cx@example.com"])
        #expect(panel.accounts.map(\.resetCredits) == [nil, "2개 남음"])
        #expect(panel.tokenTable != nil)
        #expect(panel.usageChart != nil)
    }

    /// An older settings file can still hold `"limits": false` from when the
    /// switch existed. It is ignored: the Windows show, the file is read (not
    /// set aside as `.bad`) and every other field keeps what it says.
    @Test func aFileWithTheOldLimitsSwitchOffStillShowsEveryWindowAndKeepsTheRest() throws {
        let machine = FakeMachine()
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        let store = SettingsStore(environment: machine.environment)
        let old = #"{"order": ["/a"], "chartUnit": "tokens", "accounts": {"/a": {"name": "work", "hidden": true}}, "display": {"limits": false, "email": false}}"#
        try Data(old.utf8).write(to: URL(fileURLWithPath: store.path))

        let loaded = store.load()

        #expect(loaded.order == ["/a"])
        #expect(loaded.chartUnit == .tokens)
        #expect(loaded.accounts["/a"] == AccountSettings(name: "work", isHidden: true))
        #expect(loaded.display == PanelDisplay(email: false))
        #expect(!FileManager.default.fileExists(atPath: store.setAsidePath))
        #expect(FileManager.default.fileExists(atPath: store.path))
        #expect(Self.panel(loaded.display).accounts.map { $0.windows.map(\.name) } == [["5시간", "주간", "Fable"], ["주간", "2일"]])
    }

    /// Model-Scoped Windows and Reset Credits have no display switch either:
    /// with all three off, every row and the credits line still show.
    @Test func everyWindowAndResetCreditsShowWithEverySwitchOff() {
        let panel = Self.panel(PanelDisplay(tokenTable: false, chart: false, email: false))
        #expect(panel.accounts.map { $0.windows.map(\.name) } == [["5시간", "주간", "Fable"], ["주간", "2일"]])
        #expect(panel.accounts.map(\.resetCredits) == [nil, "2개 남음"])
    }

    @Test func theTokenTableSwitchTakesTheTableOutAndLeavesTheChart() {
        let panel = Self.panel(Self.off(\.tokenTable))
        #expect(panel.tokenTable == nil)
        #expect(panel.usageChart != nil)
    }

    @Test func theChartSwitchTakesTheChartOutAndLeavesTheTable() {
        let panel = Self.panel(Self.off(\.chart))
        #expect(panel.usageChart == nil)
        #expect(panel.tokenTable != nil)
    }

    @Test func theEmailSwitchTakesEveryEmailOut() {
        #expect(Self.panel(Self.off(\.email)).accounts.map(\.email) == [nil, nil])
    }

    /// With both off nothing waits for the logs, so "읽는 중" goes too.
    @Test func withTheTableAndChartOffNothingSaysTheLogsAreBeingRead() {
        var display = PanelDisplay()
        display.tokenTable = false
        display.chart = false
        var reading = Self.snapshot()
        reading.tokenLedger = nil
        #expect(Self.panel(display, snapshot: reading).tokenReadingText == nil)
        display.chart = true
        #expect(Self.panel(display, snapshot: reading).tokenReadingText == "토큰 기록을 읽는 중…")
    }

    /// Warnings are not a display item: a problem still shows with all three off.
    @Test func withEverythingOffEachBlockKeepsItsHeadAndWarning() {
        var snapshot = Self.snapshot()
        snapshot.accounts[1].problem = .loginExpired
        let panel = Self.panel(PanelDisplay(tokenTable: false, chart: false, email: false), snapshot: snapshot)

        #expect(panel.accounts.map(\.name) == ["claude", "codex"])
        #expect(panel.accounts.map { $0.windows.map(\.name) } == [["5시간", "주간", "Fable"], ["주간", "2일"]])
        #expect(panel.accounts[1].warning?.kind == .loginExpired)
        #expect(panel.tokenTable == nil && panel.usageChart == nil)
    }

    @Test func theSwitchesAreSavedAndReadBackAfterARestart() throws {
        let machine = FakeMachine()
        let store = SettingsStore(environment: machine.environment)

        try store.update { $0.display.email = false; $0.display.chart = false }

        let restarted = SettingsStore(environment: machine.environment).load()
        #expect(restarted.display == PanelDisplay(chart: false, email: false))
    }

    // MARK: Each switch across a restart

    /// The three switches by the names they are saved under. Spelled out here, not
    /// taken from `PanelDisplay.items` or its coding keys, so a switch the list
    /// or the file loses still fails these tests.
    static let switchNames = ["tokenTable", "chart", "email"]

    static let switches: [String: WritableKeyPath<PanelDisplay, Bool> & Sendable] = [
        "tokenTable": \.tokenTable, "chart": \.chart, "email": \.email,
    ]

    static let onlyOff: [String: PanelDisplay] = [
        "tokenTable": PanelDisplay(tokenTable: false),
        "chart": PanelDisplay(chart: false),
        "email": PanelDisplay(email: false),
    ]

    static let onlyOn: [String: PanelDisplay] = [
        "tokenTable": PanelDisplay(tokenTable: true, chart: false, email: false),
        "chart": PanelDisplay(tokenTable: false, chart: true, email: false),
        "email": PanelDisplay(tokenTable: false, chart: false, email: true),
    ]

    /// What a panel shows, item by item, so two panels can be compared whole.
    static func shown(_ panel: PanelModel) -> [String] {
        panel.accounts.map { "\($0.windows.map(\.name)) \($0.email ?? "-") \($0.resetCredits ?? "-")" }
            + ["table \(panel.tokenTable != nil)", "chart \(panel.usageChart != nil)"]
    }

    /// Restarts the store, not the app: a switch surviving a real relaunch of the
    /// app and the settings screen showing it after one are checked by hand (B3).
    @Test(arguments: switchNames)
    func aSwitchTurnedOffAloneIsTheOnlyOneOffAfterARestart(name: String) throws {
        let machine = FakeMachine()
        let item = try #require(Self.switches[name])
        let expected = try #require(Self.onlyOff[name])

        try SettingsStore(environment: machine.environment).update { $0.display[keyPath: item] = false }
        let restarted = SettingsStore(environment: machine.environment).load()

        #expect(restarted.display == expected)
        #expect(Self.shown(Self.panel(restarted.display)) == Self.shown(Self.panel(expected)))
        #expect(Self.shown(Self.panel(restarted.display)) != Self.shown(Self.panel(PanelDisplay())))
    }

    /// What each switch of the settings screen, by its title, leaves off.
    /// Spelled out here so a switch tied to the wrong item fails.
    static let offFromTheTab: [String: PanelDisplay] = [
        "토큰 · API 환산 금액": PanelDisplay(tokenTable: false),
        "그래프": PanelDisplay(chart: false),
        "계정 이메일": PanelDisplay(email: false),
    ]

    /// A switch turned off the way the settings screen saves it (its item's key,
    /// as the app's `setDisplay` writes it), then the app started again: a new
    /// store, and the engine finding the Accounts and saving their order into
    /// the same file. Not covered: the panel and the settings screen showing it
    /// after a real relaunch of the app (B3).
    @Test(arguments: PanelDisplay.items.map(\.title))
    func aSwitchTurnedOffInTheSettingsTabIsStillOffAfterTheAppStartsAgain(title: String) async throws {
        let machine = FakeMachine()
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex")
        let item = try #require(PanelDisplay.items.first { $0.title == title })
        let expected = try #require(Self.offFromTheTab[title])

        try SettingsStore(environment: machine.environment).update { $0.display[keyPath: item.keyPath] = false }
        #expect(SettingsStore(environment: machine.environment).load().display == expected)

        let launched = await machine.restore()
        let restarted = SettingsStore(environment: machine.environment).load()

        #expect(launched.accounts.count == 2)
        #expect(restarted.order.count == 2)               // the launch wrote the file again
        #expect(restarted.display == expected)
        #expect(Self.shown(Self.panel(restarted.display)) == Self.shown(Self.panel(expected)))
    }

    @Test func theSettingsTabHasOneSwitchForEachItem() {
        #expect(Set(PanelDisplay.items.map(\.title)) == Set(Self.offFromTheTab.keys))
        #expect(PanelDisplay.items.count == 3)
    }

    /// A file saved before a switch existed lacks its key: that switch reads as on
    /// and the other two keep what the file says.
    @Test(arguments: switchNames)
    func aSwitchMissingFromTheFileIsOnAndTheOthersKeepTheirSavedValue(name: String) throws {
        let machine = FakeMachine()
        let others = Self.switchNames.filter { $0 != name }.map { "\"\($0)\": false" }.joined(separator: ", ")
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data("{\"display\": {\(others)}}".utf8).write(to: URL(fileURLWithPath: machine.state + "/settings.json"))

        #expect(SettingsStore(environment: machine.environment).load().display == Self.onlyOn[name])
    }

    @Test func aFileFromBeforeTheSwitchesHasEveryItemOn() throws {
        let machine = FakeMachine()
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(#"{"order": ["/a"], "display": {"email": false}}"#.utf8).write(to: URL(fileURLWithPath: machine.state + "/settings.json"))

        let loaded = SettingsStore(environment: machine.environment).load()

        #expect(loaded.order == ["/a"])
        #expect(loaded.display == PanelDisplay(email: false))
        #expect(AppSettings().display == PanelDisplay())
    }

    @Test func theSettingsScreenListsTheThreeSwitchesInOrder() {
        #expect(PanelDisplay.items.map(\.title) == ["토큰 · API 환산 금액", "그래프", "계정 이메일"])
    }

    @Test func anEmptyPanelOffersToOpenTheSettings() {
        var hidden = Self.snapshot()
        for index in hidden.accounts.indices { hidden.accounts[index].isHidden = true }
        #expect(Self.panel(PanelDisplay(), snapshot: hidden).emptyAction == "설정 열기")
        #expect(Self.panel(PanelDisplay(), snapshot: Snapshot()).emptyAction == "설정 열기")
        #expect(Self.panel(PanelDisplay()).emptyAction == nil)
        #expect(PanelFooter.settingsName == "설정")
    }
}
