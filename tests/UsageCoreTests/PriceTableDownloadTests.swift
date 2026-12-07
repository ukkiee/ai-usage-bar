import Foundation
import Testing
@testable import UsageCore

/// Keeping the price table (spec 4.6, AC-25): the built-in copy on a first run,
/// a download when the copy is more than 24 hours old, the previous copy when a
/// download fails or is not a usable table.
@Suite struct PriceTableDownloadTests {
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))
    let url = PriceTableSource.liteLLM.absoluteString

    /// The measured table with opus input at `input`: 4e-6 built in, 5e-6 and
    /// 6e-6 for downloads, so the table in use shows where it came from.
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

    func opusInput(_ snapshot: Snapshot) -> Double? {
        snapshot.priceTable?.price(for: "claude-opus-5-5")?.input
    }

    var priceRequests: [HTTPRequest] { machine.http.requests.filter { $0.url.absoluteString == url } }

    func advance(by seconds: TimeInterval) {
        machine.clock.set(machine.clock.now().addingTimeInterval(seconds))
    }

    @Test func aFirstRunUsesTheBuiltInCopyAndDownloadsOneOfItsOwn() async {
        let engine = engine()
        machine.http.reply(to: url, status: 503, body: Data())
        let failed = await engine.refresh()

        #expect(opusInput(failed) == 4e-6)
        #expect(failed.priceTableStatus == PriceTableStatus(origin: .bundled, failure: .badStatus(503), failedAt: machine.clock.now()))
        #expect(priceRequests.map(\.method) == ["GET"])
        #expect(priceRequests.map(\.timeout) == [30])

        advance(by: 3_600)
        machine.http.reply(to: url, body: table(opusInput: 5e-6))
        let downloaded = await engine.refresh()

        #expect(opusInput(downloaded) == 5e-6)
        #expect(downloaded.priceTableStatus == PriceTableStatus(origin: .downloaded, downloadedAt: machine.clock.now()))
        #expect(FileManager.default.fileExists(atPath: machine.state + "/prices.json"))
    }

    @Test func aRestartUsesTheCopyInTheStateFolderUntilItIsOlderThan24Hours() async {
        machine.http.reply(to: url, body: table(opusInput: 5e-6))
        await engine().refresh()
        let downloadedAt = machine.clock.now()
        machine.http.reply(to: url, body: table(opusInput: 6e-6))

        advance(by: 24 * 3_600)
        let restarted = engine()
        let atTheMark = await restarted.refresh()
        #expect(priceRequests.count == 1)
        #expect(opusInput(atTheMark) == 5e-6)
        #expect(atTheMark.priceTableStatus == PriceTableStatus(origin: .downloaded, downloadedAt: downloadedAt))

        advance(by: 1)
        let past = await restarted.refresh()
        #expect(priceRequests.count == 2)
        #expect(opusInput(past) == 6e-6)
    }

    /// A copy downloaded first, then a day later the server answers `body`.
    func downloadThenAnswer(_ reply: FakeHTTP.Reply, withTokensOf model: String? = nil) async -> (UsageEngine, Snapshot) {
        if let model {
            machine.makeClaudeAccount(".claude")
            machine.writeLog([LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-12-01T01:00:00Z", model: model, input: 10)],
                             to: ".claude/projects/-w/s.jsonl")
        }
        let engine = engine()
        machine.http.reply(to: url, body: table(opusInput: 5e-6))
        await engine.refresh()
        _ = await engine.waitForTokenLedger()
        advance(by: 24 * 3_600 + 1)
        machine.http.reply(to: url, reply)
        return (engine, await engine.refresh())
    }

    @Test(arguments: [
        (FakeHTTP.Reply.error(.unreachable("offline")), PriceTableFailure.unreachable),
        (.error(.timedOut), .unreachable),
        (.response(HTTPResponse(status: 404, body: Data("404: Not Found".utf8))), .badStatus(404)),
        (.response(HTTPResponse(status: 200, body: Data("{\"claude-opus-5-5\": {".utf8))), .notJSON),
        (.response(HTTPResponse(status: 200, body: Data("[1, 2]".utf8))), .notJSON),
    ])
    func aFailedOrBrokenDownloadKeepsThePreviousCopy(reply: FakeHTTP.Reply, failure: PriceTableFailure) async {
        let (_, snapshot) = await downloadThenAnswer(reply)

        #expect(opusInput(snapshot) == 5e-6)
        #expect(snapshot.priceTableStatus.origin == .downloaded)
        #expect(snapshot.priceTableStatus.failure == failure)
        #expect(snapshot.priceTableStatus.failedAt == machine.clock.now())
        let kept = try? Data(contentsOf: URL(fileURLWithPath: machine.state + "/prices.json"))
        #expect(kept.flatMap { PriceTable(json: $0) }?.price(for: "claude-opus-5-5")?.input == 5e-6)
    }

    @Test func aTableWithNoneOfTheModelsInTheLedgerIsThrownAway() async {
        let other = Fixture.body(["claude-other-9": ["input_cost_per_token": 1e-6, "output_cost_per_token": 2e-6]])
        let (_, snapshot) = await downloadThenAnswer(.response(HTTPResponse(status: 200, body: other)), withTokensOf: "claude-opus-5-5")

        #expect(opusInput(snapshot) == 5e-6)
        #expect(snapshot.priceTableStatus.failure == .noModelInUse)
    }

    @Test func aTableWithOneOfTheModelsInTheLedgerIsKeptEvenIfOthersAreMissing() async {
        let opusOnly = Fixture.body(["claude-opus-5-5": ["input_cost_per_token": 7e-6, "output_cost_per_token": 2e-5]])
        let (_, snapshot) = await downloadThenAnswer(.response(HTTPResponse(status: 200, body: opusOnly)), withTokensOf: "claude-opus-5-5")

        #expect(opusInput(snapshot) == 7e-6)
        #expect(snapshot.priceTableStatus.failure == nil)
    }

    @Test func beforeTheLedgerIsReadATableNeedsAtLeastOnePricedModel() async {
        let engine = engine()
        machine.http.reply(to: url, body: Fixture.body(["sample_spec": ["max_tokens": 1]]))
        let snapshot = await engine.refresh()

        #expect(opusInput(snapshot) == 4e-6)
        #expect(snapshot.priceTableStatus.failure == .noModelInUse)
    }

    @Test func afterAFailureTheNextTryWaitsAnHour() async {
        let (engine, _) = await downloadThenAnswer(.error(.unreachable("offline")))
        #expect(priceRequests.count == 2)

        advance(by: 5 * 60)
        await engine.refresh()
        #expect(priceRequests.count == 2)

        advance(by: 55 * 60)
        machine.http.reply(to: url, body: table(opusInput: 6e-6))
        let recovered = await engine.refresh()
        #expect(priceRequests.count == 3)
        #expect(opusInput(recovered) == 6e-6)
        #expect(recovered.priceTableStatus == PriceTableStatus(origin: .downloaded, downloadedAt: machine.clock.now()))
    }

    @Test func withNoSourceThereIsNoTableAndNoDownload() async {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(snapshot.priceTable == nil)
        #expect(snapshot.priceTableStatus == PriceTableStatus())
        #expect(priceRequests.isEmpty)
    }
}
