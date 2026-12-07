import Foundation
import Testing
@testable import UsageCore

/// `readings.json` that could not be read when the app started and reads
/// again later gives back the other Accounts' last values in the same run
/// (spec 4.14): an Account whose read then fails shows its stored Reading.
@Suite(.timeLimit(.minutes(1))) struct ReadingsReadAgainTests {
    let machine = FakeMachine()
    var readings: String { machine.state + "/readings.json" }

    func setMode(_ mode: Int, _ path: String) {
        try! FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    @Test func aStoredReadingThatReadsAgainFillsAnAccountWhoseReadFails() async throws {
        machine.makeCodexAccount(".codex")
        machine.makeCodexAccount(".codex-b")
        let usage = Fixture.capturedBody("codex-usage-1.json")
        machine.http.reply(to: Codex.usageURL, bearer: ".codex-token", body: usage)
        machine.http.reply(to: Codex.usageURL, bearer: ".codex-b-token", body: usage)
        let before = await UsageEngine(environment: machine.environment).refresh()
        try #require(before.accounts.allSatisfy { $0.reading != nil })

        // The app starts again while the file may not be read.
        setMode(0o000, readings)
        defer { setMode(0o644, readings) }
        let engine = UsageEngine(environment: machine.environment)
        let restored = await engine.restore()
        try #require(restored.accounts.allSatisfy { $0.reading == nil }, "the file was not read at launch")

        setMode(0o644, readings)
        machine.http.reply(to: Codex.usageURL, bearer: ".codex-b-token", .error(.unreachable("down")))
        let after = await engine.refresh()
        let b = try #require(after.accounts.first { $0.id == machine.path(".codex-b") })
        #expect(b.reading == before.accounts.first { $0.id == b.id }?.reading)
    }
}
