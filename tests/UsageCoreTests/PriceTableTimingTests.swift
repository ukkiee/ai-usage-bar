import Foundation
import Testing
@testable import UsageCore

/// When the kept price table is due (spec 4.6, AC-25) with the clock set back.
@Suite struct PriceTableTimingTests {
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))
    let url = PriceTableSource.liteLLM.absoluteString

    func table(opusInput input: Double) -> Data {
        var object = Fixture.json("prices-measured.json")
        var opus = object["claude-opus-5-5"] as! [String: Any]
        opus["input_cost_per_token"] = input
        object["claude-opus-5-5"] = opus
        return Fixture.body(object)
    }

    func engine() -> UsageEngine {
        UsageEngine(environment: machine.environment, priceTable: PriceTableSource(bundled: Fixture.data("prices-measured.json")))
    }

    var priceRequests: Int { machine.http.requests.filter { $0.url.absoluteString == url }.count }

    func opusInput(_ snapshot: Snapshot) -> Double? {
        snapshot.priceTable?.price(for: "claude-opus-5-5")?.input
    }

    @Test func aCopyStampedLaterThanNowIsDue() async throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try table(opusInput: 5e-6).write(to: URL(fileURLWithPath: machine.state + "/prices.json"))
        let later = machine.clock.now().addingTimeInterval(10 * 86_400)
        machine.writeJSON(["downloadedAt": later.timeIntervalSince1970], to: machine.state + "/prices-downloaded.json")
        machine.http.reply(to: url, body: table(opusInput: 6e-6))

        let snapshot = await engine().refresh()

        #expect(priceRequests == 1)
        #expect(opusInput(snapshot) == 6e-6)
        #expect(snapshot.priceTableStatus == PriceTableStatus(origin: .downloaded, downloadedAt: machine.clock.now()))
    }

    @Test func aFailureStampedLaterThanNowDoesNotHoldTheNextTry() async {
        let engine = engine()
        machine.http.reply(to: url, status: 503, body: Data())
        await engine.refresh()
        #expect(priceRequests == 1)

        machine.clock.set(machine.clock.now().addingTimeInterval(-2 * 3_600))
        machine.http.reply(to: url, body: table(opusInput: 5e-6))
        let snapshot = await engine.refresh()

        #expect(priceRequests == 2)
        #expect(opusInput(snapshot) == 5e-6)
    }
}
