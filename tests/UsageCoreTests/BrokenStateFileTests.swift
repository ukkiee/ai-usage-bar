import Foundation
import Testing
@testable import UsageCore

/// The app state folder edited by hand or left half-written (spec 4.4, 4.12,
/// AC-10, AC-36): the app keeps starting and refreshing, and what it gives up is
/// the broken Account or field only.
@Suite struct BrokenStateFileTests {
    static let t0 = FakeMachine.sampleMoment                      // 2026-12-01T09:14:03Z

    let machine = FakeMachine()

    var claude: String { machine.path(".claude") }
    var codex: String { machine.path(".codex") }
    var store: SettingsStore { SettingsStore(environment: machine.environment) }
    var settingsFile: String { machine.state + "/settings.json" }
    var badFile: String { machine.state + "/settings.json.bad" }

    func makeTwoAccounts() {
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex")
    }

    func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    func contents(_ path: String) -> String? {
        FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
    }

    /// A stored Reading as the app writes it, with a Weekly Window at `weekly`.
    static func stored(_ provider: String, weekly: Any, capturedAt: Double = t0.timeIntervalSince1970, resetsAt: Double? = nil) -> [String: Any] {
        var window: [String: Any] = ["id": "weekly", "label": "", "used": weekly]
        if let resetsAt { window["resetsAt"] = resetsAt }
        return ["provider": provider, "plan": "Max 20x", "windows": [window], "capturedAt": capturedAt]
    }

    func storeReadings(_ accounts: [String: Any]) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        machine.writeJSON(["version": 1, "accounts": accounts], to: machine.state + "/readings.json")
    }

    func menuBar(_ snapshot: Snapshot) -> [String] {
        MenuBarModel(snapshot: snapshot, now: machine.clock.now()).items.map(\.text)
    }

    // MARK: Stored readings

    @Test func aBrokenStoredReadingLosesOnlyItsOwnAccount() async throws {
        makeTwoAccounts()
        var broken = Self.stored("codex", weekly: 10)
        broken["windows"] = [["id": "weekly", "label": ""]]
        try storeReadings([claude: Self.stored("claude", weekly: 77), codex: broken])

        let restored = await machine.restore()

        #expect(restored.accounts.map(\.id) == [claude, codex])
        #expect(restored.accounts[0].reading?.window("weekly")?.used == 77)
        #expect(restored.accounts[1].reading == nil)
        #expect(menuBar(restored) == ["23%", "–"])
    }

    @Test func aStoredShareOffTheZeroToHundredScaleDropsThatAccountsReading() async throws {
        makeTwoAccounts()
        try storeReadings([claude: Self.stored("claude", weekly: 77), codex: Self.stored("codex", weekly: 130)])

        let restored = await machine.restore()

        #expect(restored.accounts[0].reading?.window("weekly")?.used == 77)
        #expect(restored.accounts[1].reading == nil)
        #expect(menuBar(restored) == ["23%", "–"])
    }

    /// A Reset or capture moment no answer could have produced (a thousand years
    /// out) would reach the countdown's arithmetic; the Account starts without it.
    @Test func aStoredMomentFarOutOfRangeDropsThatAccountsReading() async throws {
        makeTwoAccounts()
        let farReset = Self.stored("claude", weekly: 77, resetsAt: 40_000_000_000)
        let farCapture = Self.stored("codex", weekly: 10, capturedAt: 40_000_000_000)
        try storeReadings([claude: farReset, codex: farCapture])

        let restored = await machine.restore()

        #expect(restored.accounts.map(\.reading) == [nil, nil])
        #expect(menuBar(restored) == ["–", "–"])
    }

    @Test func aStoredReadingWithinRangeIsKeptAsWritten() async throws {
        makeTwoAccounts()
        let reset = Self.t0.timeIntervalSince1970 + 3 * 86_400
        try storeReadings([claude: Self.stored("claude", weekly: 77, resetsAt: reset), codex: Self.stored("codex", weekly: 100)])

        let restored = await machine.restore()

        #expect(restored.accounts[0].reading?.window("weekly")?.resetsAt == Date(timeIntervalSince1970: reset))
        #expect(menuBar(restored) == ["23%", "0%"])
    }

    // MARK: Saved order

    @Test func aSavedOrderNamingOneAccountTwiceKeepsOneAccountAndOneRequest() async throws {
        machine.makeClaudeAccount(".claude")
        try store.save(AppSettings(order: [claude, claude]))
        machine.http.reply(to: Claude.usageURL, body: Fixture.body(["limits": [ClaudeResponseTests.limit("weekly_all", 77)]]))

        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(snapshot.accounts.map(\.id) == [claude])
        #expect(machine.http.requests.filter { $0.url.absoluteString == Claude.usageURL }.count == 1)
        #expect(store.load().order == [claude])
    }

    @Test func aDuplicateInTheSavedOrderKeepsItsFirstPlace() async throws {
        makeTwoAccounts()
        try store.save(AppSettings(order: [codex, claude, codex]))

        let restored = await machine.restore()

        #expect(restored.accounts.map(\.id) == [codex, claude])
    }

    // MARK: Settings file

    @Test func aSettingsFileThatIsNotJSONIsSetAsideAndTheAppStartsOnDefaults() async throws {
        makeTwoAccounts()
        try write("{\"order\": [", to: settingsFile)

        #expect(store.load() == AppSettings())
        #expect(contents(badFile) == "{\"order\": [")
        #expect(contents(settingsFile).flatMap { try? JSONDecoder().decode(AppSettings.self, from: Data($0.utf8)) } == AppSettings())
        #expect(await machine.restore().accounts.map(\.name) == ["claude", "codex"])
        #expect(contents(badFile) == "{\"order\": [")
    }

    @Test func aSettingsFileThatIsNotAJSONObjectIsSetAsideToo() throws {
        try write("[1, 2]", to: settingsFile)

        #expect(store.load() == AppSettings())
        #expect(contents(badFile) == "[1, 2]")
    }

    /// The newest unreadable file is the one the user last worked on.
    @Test func aNewerUnreadableFileReplacesAnOlderSetAsideOne() throws {
        try write("older", to: badFile)
        try write("newer", to: settingsFile)

        #expect(store.load() == AppSettings())
        #expect(contents(badFile) == "newer")
    }

    @Test func anUpdateOverAnUnreadableFileSetsItAsideAndKeepsTheChange() throws {
        try write("not json", to: settingsFile)

        try store.update { $0.chartUnit = .tokens }

        #expect(contents(badFile) == "not json")
        #expect(store.load() == AppSettings(chartUnit: .tokens))
    }

    @Test func oneAccountWithAFieldOfTheWrongTypeAloneGoesBackToItsDefaults() async throws {
        machine.makeClaudeAccount(".claude-a")
        machine.makeClaudeAccount(".claude-b")
        let a = machine.path(".claude-a"), b = machine.path(".claude-b")
        let file: [String: Any] = [
            "accounts": [a: ["name": "Work", "hidden": true], b: ["name": 5, "badge": "Q"]],
            "order": [b, a],
            "chartUnit": "tokens",
        ]
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        machine.writeJSON(file, to: settingsFile)

        let loaded = store.load()

        #expect(loaded.accounts == [a: AccountSettings(name: "Work", isHidden: true)])
        #expect(loaded.order == [b, a])
        #expect(loaded.chartUnit == .tokens)
        #expect(!FileManager.default.fileExists(atPath: badFile))
        let accounts = await machine.restore().accounts
        #expect(accounts.map(\.name) == ["claude-b", "Work"])
        #expect(accounts.map(\.isHidden) == [false, true])
    }

    @Test func oneTopLevelFieldOfTheWrongTypeAloneGoesBackToItsDefault() throws {
        let a = machine.path(".claude-a")
        let file: [String: Any] = [
            "accounts": [a: ["name": "Work"]],
            "order": "oops",
            "addedFolders": 7,
            "launchAtLoginSet": true,
        ]
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        machine.writeJSON(file, to: settingsFile)

        var expected = AppSettings(accounts: [a: AccountSettings(name: "Work")], launchAtLoginSet: true)
        // The added folders read as none; what stood there is kept for the next
        // save, and the list counts as not known whole (spec 4.14).
        expected.unreadAddedFolders = .field(.number(7))
        #expect(store.load() == expected)

        machine.writeJSON(["accounts": [a], "order": [a]], to: settingsFile)
        #expect(store.load() == AppSettings(order: [a]))
        #expect(!FileManager.default.fileExists(atPath: badFile))
    }
}
