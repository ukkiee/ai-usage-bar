import Foundation
import Testing
@testable import UsageCore

/// No number in a transcript or rollout stops the app. A field that is not a
/// whole, non-negative number an Int holds counts as 0; a line whose fields
/// add up past Int is skipped; sums that would pass Int stop at Int.max.
/// Every other line and Account reads as before.
@Suite struct LedgerNumberTests {
    /// 2026-12-01 12:00 in Seoul. Every line below is on 2026-11-30 Seoul time.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    typealias Usage = LedgerLog.Usage

    var claude: String { machine.path(".claude") }
    var codex: String { machine.path(".codex") }

    /// A transcript line whose usage fields are set as raw JSON values.
    func claudeLine(_ id: String, _ fields: [String: Any]) throws -> String {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(LedgerLog.claude(id: id, request: "r-" + id, session: "s", at: "2026-11-30T01:00:00Z").utf8)) as? [String: Any])
        var message = try #require(object["message"] as? [String: Any])
        var usage = try #require(message["usage"] as? [String: Any])
        usage.removeValue(forKey: "cache_creation")
        for (key, value) in fields { usage[key] = value }
        message["usage"] = usage
        object["message"] = message
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    func ledger() async -> TokenLedger {
        await machine.readLedger(UsageEngine(environment: machine.environment))
    }

    @Test func aTranscriptLineAddingUpPastIntIsSkipped() async throws {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([
            try claudeLine("big", ["input_tokens": Int.max, "output_tokens": 1]),
            try claudeLine("ok", ["input_tokens": 3]),
        ], to: ".claude/projects/-w/a.jsonl")

        #expect(await ledger().usage(account: claude, period: .last7Days) == TokenCounts(input: 3, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: 3))
    }

    @Test func linesWhoseSumPassesIntStopAtIntMax() async throws {
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        let half = Int.max / 2 + 1
        machine.writeLog([try claudeLine("a", ["output_tokens": half]), try claudeLine("b", ["output_tokens": half])],
                         to: ".claude/projects/-w/a.jsonl")
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T00:00:00Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: 5, total: 5), last: Usage(input: 5, total: 5)),
        ], to: ".codex/sessions/2026/11/30/rollout-a.jsonl")

        let ledger = await ledger()
        #expect(ledger.usage(account: claude, period: .last7Days).output == Int.max)
        #expect(ledger.usage(account: claude, period: .last7Days).tokenUsage == Int.max)
        #expect(ledger.usage(account: codex, period: .last7Days).tokenUsage == 5)
    }

    @Test func aFieldThatIsNoWholeNonNegativeIntCountsAsZero() async throws {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([
            try claudeLine("huge", ["input_tokens": 1e30, "output_tokens": 2]),
            try claudeLine("fraction", ["input_tokens": 1.5, "output_tokens": 4]),
            try claudeLine("negative", ["input_tokens": -9, "output_tokens": 8]),
            try claudeLine("bool", ["input_tokens": true, "output_tokens": 16]),
        ], to: ".claude/projects/-w/a.jsonl")

        #expect(await ledger().usage(account: claude, period: .last7Days) == TokenCounts(input: 0, output: 30, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: 30))
    }

    @Test func rolloutTotalsAtTheEdgesOfIntNeitherStopTheAppNorCount() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T00:00:00Z"),
            // Cached far below zero would make input minus cached pass Int.
            LedgerLog.tokenCount(at: "2026-11-30T00:00:01Z", total: Usage(input: -Int.max, total: 0), last: Usage(input: 5, cached: -Int.max, total: 0)),
            // From a total far below zero to one far above it.
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: Int.max, total: 7), last: Usage(input: 7, total: 7)),
        ], to: ".codex/sessions/2026/11/30/rollout-a.jsonl")

        let usage = await ledger().usage(account: codex, period: .last7Days)
        // First event: input 5, cached read as 0. Second: total input 0 -> Int.max, total 0 -> 7.
        #expect(usage.tokenUsage == 7)
        #expect(usage.input == Int.max)
    }
}
