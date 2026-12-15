import Foundation
import Testing
@testable import UsageCore

/// The Account screen's "Model limits" switches: saved per
/// Account by window id, taking only that Account's row out of the panel,
/// kept across a restart and while a reading lacks the window.
@Suite struct ModelLimitSettingsTests {
    static let nine = PanelModelTests.nine
    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    static let fable = UsageWindow.modelScopedID("Fable")

    static func claude(_ name: String, fable: Bool = true) -> AccountSnapshot {
        PanelModelTests.account([
            UsageWindow(id: UsageWindow.sessionID, used: 10),
            UsageWindow(id: UsageWindow.weeklyID, used: 28),
        ] + (fable ? [UsageWindow(id: Self.fable, label: "Fable", used: 0)] : []), name: name)
    }

    static func panel(_ snapshot: Snapshot, _ settings: AppSettings) -> PanelModel {
        PanelModel(snapshot: snapshot, now: nine, timeZone: seoul, display: settings.display, offModelLimits: settings.offModelLimits)
    }

    @Test func turningFableOffForOneAccountTakesOnlyItsRowOut() throws {
        let snapshot = Snapshot(accounts: [Self.claude("claude"), Self.claude("claude-sub")])
        var settings = AppSettings()
        settings.setModelLimit(Self.fable, on: false, for: snapshot.accounts[0].id)

        let panel = Self.panel(snapshot, settings)

        #expect(panel.accounts.map { $0.windows.map(\.name) } == [["5시간", "주간"], ["5시간", "주간", "Fable"]])
        // The menu bar shows the Weekly Window and takes no settings.
        #expect(MenuBarModel(snapshot: snapshot, now: Self.nine).items.map(\.text) == ["72%", "72%"])
    }

    @Test func theSwitchIsSavedByWindowIdAndReadBackAfterARestart() throws {
        let machine = FakeMachine()
        let id = machine.path(".claude")
        try SettingsStore(environment: machine.environment).update { $0.setModelLimit(Self.fable, on: false, for: id) }

        let restarted = SettingsStore(environment: machine.environment).load()
        let saved = try String(contentsOfFile: machine.state + "/settings.json", encoding: .utf8)

        #expect(restarted.accounts[id]?.offModelLimits == ["weekly_scoped:Fable"])
        #expect(restarted.offModelLimits == [id: ["weekly_scoped:Fable"]])
        #expect(saved.contains("\"offModelLimits\" : [\n        \"weekly_scoped:Fable\""))

        try SettingsStore(environment: machine.environment).update { $0.setModelLimit(Self.fable, on: true, for: id) }
        let back = SettingsStore(environment: machine.environment).load()
        #expect(back.accounts[id]?.offModelLimits == [])
        #expect(back.offModelLimits.isEmpty)
        #expect(!(try String(contentsOfFile: machine.state + "/settings.json", encoding: .utf8)).contains("offModelLimits"))
    }

    /// A reading without the window does not forget it was switched off.
    @Test func aSwitchedOffWindowStaysOffWhileAReadingLacksIt() {
        var settings = AppSettings()
        let without = Snapshot(accounts: [Self.claude("claude", fable: false)])
        settings.setModelLimit(Self.fable, on: false, for: without.accounts[0].id)

        #expect(SettingsModel(snapshot: without, settings: settings, launchAtLogin: true, version: "0", homeDirectory: "", now: .now).accounts[0].modelLimits.isEmpty)
        #expect(settings.offModelLimits == [without.accounts[0].id: [Self.fable]])

        let with = Snapshot(accounts: [Self.claude("claude")])
        let row = SettingsModel(snapshot: with, settings: settings, launchAtLogin: true, version: "0", homeDirectory: "", now: .now).accounts[0]
        #expect(row.modelLimits.map(\.title) == ["Fable"])
        #expect(row.modelLimits.map(\.isOn) == [false])
        #expect(Self.panel(with, settings).accounts[0].windows.map(\.name) == ["5시간", "주간"])
    }

    @Test func eachModelScopedWindowGetsASwitchOnByDefaultAndOthersNone() {
        let codex = PanelModelTests.account([UsageWindow(id: UsageWindow.weeklyID, used: 50)], name: "codex", provider: .codex)
        let rows = SettingsModel(snapshot: Snapshot(accounts: [Self.claude("claude"), codex]), settings: AppSettings(), launchAtLogin: true, version: "0", homeDirectory: "", now: .now).accounts

        #expect(rows.map { $0.modelLimits.map(\.id) } == [[Self.fable], []])
        #expect(rows[0].modelLimits.map(\.isOn) == [true])
        #expect(rows[0].modelLimits.map(\.switchName) == ["claude Fable 한도"])
        #expect(SettingsAccountRow.modelLimitsTitle == "모델별 한도")
    }

    /// A settings file that holds per-window display switches (`modelLimits`,
    /// `resetCredits`) is read as everything shown.
    @Test func anOldFilesModelLimitsAndResetCreditsSwitchesAreIgnored() throws {
        let machine = FakeMachine()
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(#"{"display": {"modelLimits": false, "resetCredits": false, "chart": false}}"#.utf8)
            .write(to: URL(fileURLWithPath: machine.state + "/settings.json"))

        let loaded = SettingsStore(environment: machine.environment).load()
        var codex = PanelModelTests.account([UsageWindow(id: UsageWindow.weeklyID, used: 50)], name: "codex", provider: .codex)
        codex.resetCredits = 2
        let panel = Self.panel(Snapshot(accounts: [Self.claude("claude"), codex]), loaded)

        #expect(loaded.display == PanelDisplay(chart: false))
        #expect(loaded.offModelLimits.isEmpty)
        #expect(panel.accounts[0].windows.map(\.name) == ["5시간", "주간", "Fable"])
        #expect(panel.accounts[1].resetCredits == "2개 남음")
    }

    /// One Account's broken list costs only that list.
    @Test func aBrokenOffListReadsAsEveryWindowOnAndKeepsTheName() throws {
        let machine = FakeMachine()
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(#"{"accounts": {"/a": {"name": "work", "offModelLimits": "Fable"}, "/b": {"offModelLimits": ["weekly_scoped:Fable", "weekly_scoped:Fable"]}}}"#.utf8)
            .write(to: URL(fileURLWithPath: machine.state + "/settings.json"))

        let loaded = SettingsStore(environment: machine.environment).load()

        #expect(loaded.accounts["/a"]?.name == "work")
        #expect(loaded.accounts["/a"]?.offModelLimits == [])
        #expect(loaded.accounts["/b"]?.offModelLimits == ["weekly_scoped:Fable"])
    }
}
