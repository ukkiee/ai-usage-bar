import Foundation
import Testing
@testable import UsageCore

@Suite struct ClaudeUsageTests {
    @Test func theMeasuredSampleShowsSixtyNinePercentLeftThisWeekInGreen() async {
        let machine = FakeMachine()
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth())
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))

        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let bar = MenuBarModel(snapshot: snapshot, now: machine.clock.now())

        #expect(bar.items.map(\.text) == ["69%"])
        #expect(bar.items.map(\.tone) == [.level(.green)])
    }

    @Test func theSampleHasAFableWindowFullyLeftNoSessionWindowAndTheUltraPlan() async {
        let machine = FakeMachine()
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth())
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))

        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let reading = snapshot.accounts.first?.reading

        #expect(reading?.windows.map(\.id) == ["weekly", "weekly_scoped:Fable"])
        #expect(reading?.window("weekly_scoped:Fable").map { PercentFormat.left(used: $0.used) } == 100)
        #expect(reading?.window("weekly_scoped:Fable")?.label == "Fable")
        #expect(reading?.window("session") == nil)
        #expect(reading?.plan == "Ultra")
    }

    @Test func theUsageRequestCarriesExactlyTheHeadersClaudeCodeSends() async {
        let machine = FakeMachine()
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth(token: "tok"))
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))

        _ = await UsageEngine(environment: machine.environment).refresh()

        let request = machine.http.requests.first
        #expect(request?.method == "GET")
        #expect(request?.url.absoluteString == "https://api.anthropic.com/api/oauth/usage")
        #expect(request?.headers == [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "claude-code/2.1.69",
            "Authorization": "Bearer tok",
        ])
        #expect(request?.timeout == 15)
    }
}
