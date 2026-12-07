import Foundation
import Testing
@testable import UsageCore

/// Token ledger into API-Equivalent Cost (spec 4.6, AC-24), with the measured
/// LiteLLM entries for claude-opus-5-5 and gpt-6.2-astra (spec 8):
///
///   claude-opus-5-5  input 4e-6, output 2e-5, 5m write 5e-6, 1h write 8e-6,
///                    read 2e-7, fast ×2, us ×1.1
///   gpt-6.2-astra    input 8e-6, output 4e-5, cache write 1e-5, read 4e-7
///
/// Every expected amount below is worked out by hand from those numbers.
@Suite struct PricingTests {
    /// 2026-12-01 12:00 in Seoul. Every line below is on 2026-11-30 Seoul time.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))
    let time = "2026-11-30T01:00:00Z"

    /// An engine with the measured table built in; downloads fail (no reply scripted).
    func engine(bundled: Data = Fixture.data("prices-measured.json")) -> UsageEngine {
        UsageEngine(environment: machine.environment, priceTable: PriceTableSource(bundled: bundled))
    }

    func cost(_ account: String, _ engine: UsageEngine, period: TokenPeriod = .last7Days) async -> APIEquivalentCost {
        await engine.refresh()
        let snapshot = await engine.waitForTokenLedger()
        return snapshot.tokenLedger!.cost(account: machine.path(account), period: period, prices: snapshot.priceTable)
    }

    /// input 1,000, output 2,000, read 100,000, 5m write 10,000, 1h write 20,000.
    func claudeLine(id: String = "m1", model: String = "claude-opus-5-5", usage extra: [String: Any] = [:]) -> String {
        var line = Fixture.json("claude-transcript.json")
        var message = line["message"] as! [String: Any]
        var usage = message["usage"] as! [String: Any]
        usage["input_tokens"] = 1_000
        usage["output_tokens"] = 2_000
        usage["cache_read_input_tokens"] = 100_000
        usage["cache_creation_input_tokens"] = 30_000
        usage["cache_creation"] = ["ephemeral_5m_input_tokens": 10_000, "ephemeral_1h_input_tokens": 20_000]
        usage.removeValue(forKey: "iterations")
        for (key, value) in extra { usage[key] = value }
        message["usage"] = usage
        message["model"] = model
        message["id"] = id
        line["message"] = message
        line["requestId"] = "req-" + id
        line["timestamp"] = time
        return String(decoding: try! JSONSerialization.data(withJSONObject: line), as: UTF8.self)
    }

    @Test func aClaudeLineCostsEachFieldAtItsOwnPriceWithOneHourWritesAtTheirs() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([claudeLine()], to: ".claude/projects/-w/s.jsonl")

        // 1,000 × 4e-6 + 2,000 × 2e-5 + 100,000 × 2e-7 + 10,000 × 5e-6 + 20,000 × 8e-6
        // = 0.004 + 0.04 + 0.02 + 0.05 + 0.16 = 0.274
        let cost = await cost(".claude", engine())
        #expect(abs(cost.dollars - 0.274) < 1e-9)
        #expect(!cost.isLowerBound)
        #expect(NumberFormat.dollars(cost) == "$0.27")
    }

    /// The measured table with `change` applied to the entries.
    func table(_ change: (inout [String: Any]) -> Void) -> Data {
        var object = Fixture.json("prices-measured.json")
        change(&object)
        return Fixture.body(object)
    }

    func removing(_ field: String, from model: String) -> Data {
        table { object in
            var entry = object[model] as! [String: Any]
            entry.removeValue(forKey: field)
            object[model] = entry
        }
    }

    @Test func withNoOneHourPriceOneHourWritesCostTheFiveMinutePrice() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([claudeLine()], to: ".claude/projects/-w/s.jsonl")

        // As above with 20,000 × 5e-6 = 0.1 for the 1h writes: 0.004 + 0.04 + 0.02 + 0.05 + 0.1
        let cost = await cost(".claude", engine(bundled: removing("cache_creation_input_token_cost_above_1hr", from: "claude-opus-5-5")))
        #expect(abs(cost.dollars - 0.214) < 1e-9)
    }

    @Test(arguments: [
        // speed, inference_geo, cost: 0.274 × 2, × 1.1, × 2 × 1.1, × 1
        ("fast", "global", 0.548),
        ("standard", "us", 0.3014),
        ("fast", "us", 0.6028),
        ("standard", "global", 0.274),
    ])
    func fastAndUSLinesCostTheirMultiplierMore(speed: String, geo: String, dollars: Double) async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([claudeLine(usage: ["speed": speed, "inference_geo": geo])], to: ".claude/projects/-w/s.jsonl")

        let cost = await cost(".claude", engine())
        #expect(abs(cost.dollars - dollars) < 1e-9)
    }

    @Test func aFastLineAndAStandardLineOfOneModelEachKeepTheirOwnPrice() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([
            claudeLine(id: "m1", usage: ["speed": "fast"]),
            claudeLine(id: "m2", usage: ["speed": "standard"]),
        ], to: ".claude/projects/-w/s.jsonl")

        // 0.274 × 2 + 0.274; the tokens still add up as one model.
        let engine = engine()
        let cost = await cost(".claude", engine)
        #expect(abs(cost.dollars - 0.822) < 1e-9)
        let byModel = await engine.snapshot.tokenLedger!.usageByModel(account: machine.path(".claude"), period: .today)
        #expect(byModel.isEmpty)
        let week = await engine.snapshot.tokenLedger!.usageByModel(account: machine.path(".claude"), period: .last7Days)
        #expect(week["claude-opus-5-5"]?.tokenUsage == 266_000)
    }

    typealias Usage = LedgerLog.Usage

    /// One Codex event: input 100,000 of which 60,000 cached, cache write 1,000,
    /// output 5,000.
    func writeCodexRollout(model: String = "gpt-6.2-astra") {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        let usage = Usage(input: 100_000, cached: 60_000, cacheWrite: 1_000, output: 5_000, total: 105_000)
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T00:00:00Z"),
            LedgerLog.turnContext(model: model, at: "2026-11-30T00:00:01Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: usage, last: usage),
        ], to: ".codex/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl")
    }

    @Test func aCodexEventCostsInputWithoutTheCacheAndTheCacheAtItsOwnPrices() async {
        writeCodexRollout()

        // (100,000 − 60,000) × 8e-6 + 60,000 × 4e-7 + 1,000 × 1e-5 + 5,000 × 4e-5
        // = 0.32 + 0.024 + 0.01 + 0.2 = 0.554
        let cost = await cost(".codex", engine())
        #expect(abs(cost.dollars - 0.554) < 1e-9)
        #expect(!cost.isLowerBound)
    }

    @Test func withNoCacheWritePriceCodexCacheWritesCostTheInputPrice() async {
        writeCodexRollout()

        // As above with 1,000 × 8e-6 = 0.008 for the cache write.
        let cost = await cost(".codex", engine(bundled: removing("cache_creation_input_token_cost", from: "gpt-6.2-astra")))
        #expect(abs(cost.dollars - 0.552) < 1e-9)
    }

    @Test func aModelPricedOnlyUnderAPrefixedKeyIsUnpricedAndMakesTheCostALowerBound() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([
            claudeLine(id: "m1"),
            claudeLine(id: "m2", model: "claude-sonnet-5-5"),
        ], to: ".claude/projects/-w/s.jsonl")
        // Measured: the opus entry also sits under prefixed keys; here sonnet has only those.
        let prefixed = table { object in
            let opus = object["claude-opus-5-5"]!
            object["us.anthropic.claude-sonnet-5-5"] = opus
            object["anthropic/claude-sonnet-5-5"] = opus
            object["vertex_ai/claude-sonnet-5-5"] = opus
        }

        // Only the opus line: 0.274, with a "+".
        let cost = await cost(".claude", engine(bundled: prefixed))
        #expect(abs(cost.dollars - 0.274) < 1e-9)
        #expect(cost.isLowerBound)
        #expect(NumberFormat.dollars(cost) == "$0.27+")
    }

    /// The copy the app ships with (Sources/AIUsageBar/Resources/prices.json) is a
    /// usable table with the measured prices.
    @Test func theBuiltInCopyPricesTheMeasuredModelsAsMeasured() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AIUsageBar/Resources/prices.json")
        let table = try #require(PriceTable(json: Data(contentsOf: path)))
        let measured = try #require(PriceTable(json: Fixture.data("prices-measured.json")))

        #expect(table.price(for: "claude-opus-5-5") == measured.price(for: "claude-opus-5-5"))
        #expect(table.price(for: "gpt-6.2-astra") == measured.price(for: "gpt-6.2-astra"))
        #expect(table.price(for: "codex-auto-review") == nil)
    }

    @Test func aCostOnOneDateLeavesTheOtherDatesOut() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([claudeLine(id: "m1")], to: ".claude/projects/-w/s.jsonl")
        let engine = engine()
        await engine.refresh()
        let snapshot = await engine.waitForTokenLedger()
        let ledger = snapshot.tokenLedger!

        let lineDay = ledger.cost(account: machine.path(".claude"), day: LedgerDay(year: 2026, month: 11, day: 30), prices: snapshot.priceTable)
        let today = ledger.cost(account: machine.path(".claude"), day: LedgerDay(year: 2026, month: 12, day: 1), prices: snapshot.priceTable)
        #expect(abs(lineDay.dollars - 0.274) < 1e-9)
        #expect(today == .zero)
    }
}
