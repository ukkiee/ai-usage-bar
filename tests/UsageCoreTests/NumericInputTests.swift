import Foundation
import Testing
@testable import UsageCore

/// No number in a usage answer, a price table (downloaded or kept) or the state
/// folder stops the app (AC-9, AC-19, AC-25, AC-31): a value that cannot be
/// represented is an answer field left out or a model left unpriced.
@Suite struct NumericInputTests {
    static let t0 = FakeMachine.sampleMoment
    let machine = FakeMachine()
    let priceURL = PriceTableSource.liteLLM.absoluteString

    func codexAnswer(primary: [String: Any], secondary: [String: Any]? = nil, credits: Any? = nil) -> Data {
        var body = CodexUsageTests.answer(primary: primary, secondary: secondary)
        if let credits { body["rate_limit_reset_credits"] = ["available_count": credits] }
        return Fixture.body(body)
    }

    func codexRefresh(_ body: Data) async -> AccountSnapshot? {
        machine.makeCodexAccount(".codex")
        machine.http.reply(to: Codex.usageURL, body: body)
        return await UsageEngine(environment: machine.environment).refresh().accounts.first
    }

    // MARK: Usage answers

    @Test(.timeLimit(.minutes(1)))
    func aWindowLengthNoIntegerCanHoldLeavesThatWindowOutAndTheOtherAccountStands() async {
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex")
        machine.http.reply(to: Claude.usageURL, body: Fixture.body(["limits": [ClaudeResponseTests.limit("weekly_all", 77)]]))
        machine.http.reply(to: Codex.usageURL, body: codexAnswer(
            primary: CodexUsageTests.window(used: 40, seconds: 1e300),
            secondary: CodexUsageTests.window(used: 13, seconds: 604_800),
            credits: 1e300
        ))

        let accounts = await UsageEngine(environment: machine.environment).refresh().accounts

        #expect(accounts.map(\.provider) == [.claude, .codex])
        #expect(accounts[0].reading?.window("weekly")?.used == 77)
        #expect(accounts[1].reading?.windows.map(\.id) == ["weekly"])
        #expect(accounts[1].resetCredits == nil)
    }

    @Test func aWindowLengthWithAFractionIsNoLengthWeKnow() async {
        let codex = await codexRefresh(codexAnswer(
            primary: CodexUsageTests.window(used: 40, seconds: 18_000.5),
            secondary: CodexUsageTests.window(used: 13, seconds: 604_800)
        ))

        #expect(codex?.reading?.windows.map(\.id) == ["weekly"])
    }

    @Test(arguments: [2.5, -1, 1e300])
    func aCreditCountThatIsNotACountDrawsNoCreditLine(count: Double) async {
        let codex = await codexRefresh(codexAnswer(primary: CodexUsageTests.window(), credits: count))

        #expect(codex?.reading?.windows.map(\.id) == ["weekly"])
        #expect(codex?.resetCredits == nil)
    }

    @Test func aWholeCreditCountIsKept() async {
        let codex = await codexRefresh(codexAnswer(primary: CodexUsageTests.window(), credits: 3))

        #expect(codex?.resetCredits == 3)
    }

    // MARK: Price tables

    static func entry(input: Any = 5e-6, output: Any = 2.5e-5, fast: Any? = nil) -> [String: Any] {
        var entry: [String: Any] = ["input_cost_per_token": input, "output_cost_per_token": output]
        if let fast { entry["provider_specific_entry"] = ["fast": fast] }
        return entry
    }

    @Test func aPriceOrMultiplierThatIsHugeOrNegativeLeavesThatModelUnpriced() {
        let table = PriceTable(json: Fixture.body([
            "ok": Self.entry(fast: 2),
            "huge-input": Self.entry(input: 1e300),
            "negative-output": Self.entry(output: -2.5e-5),
            "huge-cache": Self.entry().merging(["cache_read_input_token_cost": 1e300]) { _, new in new },
            "huge-multiplier": Self.entry(fast: 1e300),
            "negative-multiplier": Self.entry(fast: -2),
        ]))

        #expect(table?.models.keys.sorted() == ["ok"])
        #expect(table?.price(for: "ok")?.multipliers == ["fast": 2])
    }

    @Test func theMeasuredTableKeepsEveryModel() {
        let measured = Fixture.json("prices-measured.json").filter { $0.value is [String: Any] }
        let table = PriceTable(json: Fixture.data("prices-measured.json"))

        #expect(table?.models.count == measured.count)
    }

    @Test(.timeLimit(.minutes(1)))
    func aKeptCopyWithAHugePriceLeavesThatModelUnpricedAndTheRestPriced() async throws {
        var object = Fixture.json("prices-measured.json")
        var opus = object["claude-opus-5-5"] as! [String: Any]
        opus["input_cost_per_token"] = 1e300
        object["claude-opus-5-5"] = opus
        let priced = Fixture.json("prices-measured.json").keys.filter { $0 != "claude-opus-5-5" && Fixture.json("prices-measured.json")[$0] is [String: Any] }
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        machine.writeJSON(object, to: machine.state + "/prices.json")
        machine.writeJSON(["downloadedAt": Self.t0.timeIntervalSince1970], to: machine.state + "/prices-downloaded.json")
        let engine = UsageEngine(environment: machine.environment, priceTable: PriceTableSource(bundled: Fixture.data("prices-measured.json")))

        let snapshot = await engine.refresh()

        #expect(machine.http.requests.filter { $0.url.absoluteString == priceURL }.isEmpty)
        #expect(snapshot.priceTable?.price(for: "claude-opus-5-5") == nil)
        #expect(!priced.isEmpty)
        #expect(priced.allSatisfy { snapshot.priceTable?.price(for: $0) != nil })
    }

    // MARK: Number text

    @Test func aCostTooLargeForCentsIsStillWrittenInWholeDollars() {
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: 1e17)) == "$100,000,000,000,000,000")
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: 1e17, isLowerBound: true)) == "$100,000,000,000,000,000+")
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: 1234.5)) == "$1,235")
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: 99.994)) == "$99.99")
    }

    @Test func aCostThatIsNoNumberIsADash() {
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: .infinity)) == "–")
        #expect(NumberFormat.dollars(APIEquivalentCost(dollars: .nan, isLowerBound: true)) == "–")
    }

    @Test func theLargestTokenCountIsWrittenWithoutOverflow() {
        #expect(NumberFormat.tokens(Int.max) == "9,223,372,037B")
        #expect(NumberFormat.tokens(999_950) == "1.0M")
        #expect(NumberFormat.tokens(1_049_949) == "1.0M")
        #expect(NumberFormat.tokens(99_950) == "100K")
    }
}
