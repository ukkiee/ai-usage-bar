import Foundation
import Testing
@testable import UsageCore

/// A settings file the app cannot read, broken or not readable at all, is moved
/// to `settings.json.bad` and the app starts on the defaults. When it cannot be
/// moved, it stays where it is, untouched, and this run's changes live in memory,
/// seen by every store in the process (spec 4.14, AC-36).
@Suite(.serialized, .timeLimit(.minutes(1))) struct SettingsSetAsideTests {
    let machine = FakeMachine()

    var claude: String { machine.path(".claude") }
    var codex: String { machine.path(".codex") }
    var settingsFile: String { machine.state + "/settings.json" }
    var badFile: String { machine.state + "/settings.json.bad" }

    func store() -> SettingsStore { SettingsStore(environment: machine.environment) }

    func writeSettings(_ text: String) {
        try! FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: URL(fileURLWithPath: settingsFile))
    }

    func setMode(_ mode: Int, _ path: String) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    func bytes(_ path: String) -> Data? {
        setMode(0o600, path)
        return FileManager.default.contents(atPath: path)
    }

    /// The order saved when the engine first finds its Accounts goes through
    /// `update`, the path every change takes.
    func refreshKeepsGoing() async {
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex")
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        #expect(snapshot.accounts.map(\.id) == [claude, codex])
    }

    @Test func aBrokenFileThatCannotBeMovedAsideStaysUntouchedAndChangesLiveInMemory() async throws {
        let original = "{ \"order\": [ oops"
        writeSettings(original)
        try FileManager.default.createDirectory(atPath: badFile, withIntermediateDirectories: true)

        await refreshKeepsGoing()
        try store().update { $0.setName("일", for: claude) }

        #expect(bytes(settingsFile) == Data(original.utf8))
        // Another store in the process (the panel's, the settings screen's) sees the change.
        let seen = store().load()
        #expect(seen.order == [claude, codex])
        #expect(seen.accounts[claude]?.name == "일")
    }

    @Test func aFileThatCannotBeReadIsMovedAsideWithItsBytes() async throws {
        let original = "{ \"order\": [\"keep-me\"] }"
        writeSettings(original)
        setMode(0o000, settingsFile)
        defer { setMode(0o600, settingsFile); setMode(0o600, badFile) }

        await refreshKeepsGoing()

        #expect(bytes(badFile) == Data(original.utf8))
        #expect(store().load().order == [claude, codex])
    }

    @Test func aFileThatCannotBeReadNorMovedAsideStaysUntouched() async throws {
        let original = "{ \"order\": [\"keep-me\"] }"
        writeSettings(original)
        try FileManager.default.createDirectory(atPath: badFile, withIntermediateDirectories: true)
        setMode(0o000, settingsFile)
        defer { setMode(0o600, settingsFile) }

        await refreshKeepsGoing()
        try store().update { $0.chartUnit = .tokens }

        #expect(bytes(settingsFile) == Data(original.utf8))
        #expect(store().load().chartUnit == .tokens)
    }
}
