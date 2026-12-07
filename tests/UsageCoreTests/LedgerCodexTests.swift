import Foundation
import Testing
@testable import UsageCore

/// Codex rollouts into the token ledger (AC-22): increments from the running
/// totals, the first event's own usage, `info: null`, a total that drops, the
/// model from the turn before, and which Account a rollout belongs to.
@Suite struct LedgerCodexTests {
    /// 2026-12-01 12:00 in Seoul. Every event below is on 2026-11-30 Seoul time.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    func engine() -> UsageEngine { UsageEngine(environment: machine.environment) }

    typealias Usage = LedgerLog.Usage

    @Test func eventsAddWhatTheRunningTotalGrewByUnderTheModelOfTheTurnBefore() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T00:00:00Z"),
            LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z"),
            // A fork carries 840 tokens of its parent in the first total; only its
            // own last usage counts: input 200 of which 100 cached, output 10.
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z",
                                 total: Usage(input: 1000, cached: 600, output: 50, total: 1050),
                                 last: Usage(input: 200, cached: 100, output: 10, total: 210)),
            LedgerLog.tokenCountWithoutInfo(at: "2026-11-30T00:00:03Z"),
            // Last usage with every field 0 but the total: the running totals say
            // input +300 (cached +200), output +30.
            LedgerLog.tokenCount(at: "2026-11-30T00:00:04Z",
                                 total: Usage(input: 1300, cached: 800, output: 80, total: 1380),
                                 last: Usage(total: 330)),
            LedgerLog.turnContext(model: "gpt-b", at: "2026-11-30T00:00:05Z"),
            // input +200 (cached +100), cache write +30, output +20.
            LedgerLog.tokenCount(at: "2026-11-30T00:00:06Z",
                                 total: Usage(input: 1500, cached: 900, cacheWrite: 30, output: 100, total: 1600),
                                 last: Usage(input: 200, cached: 100, cacheWrite: 30, output: 20, total: 220)),
            // The running total went down: nothing is added.
            LedgerLog.tokenCount(at: "2026-11-30T00:00:07Z",
                                 total: Usage(input: 1400, cached: 850, cacheWrite: 30, output: 90, total: 1490),
                                 last: Usage(input: 5, output: 5, total: 10)),
        ], to: ".codex/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl")

        let byModel = await machine.readLedger(engine()).usageByModel(account: machine.path(".codex"), period: .last7Days)

        // gpt-a: input (200-100) + (300-200), cached 100 + 200, output 10 + 30, total 210 + 330.
        #expect(byModel["gpt-a"] == TokenCounts(input: 200, output: 40, cacheRead: 300, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: 540))
        // gpt-b: input 200-100, cached 100, write 30, output 20, total 220.
        #expect(byModel["gpt-b"] == TokenCounts(input: 100, output: 20, cacheRead: 100, cacheWrite5m: 30, cacheWrite1h: 0, tokenUsage: 220))
        #expect(byModel.count == 2)
    }

    /// One event worth `tokens`, all of it plain input.
    func rollout(creator: String?, tokens: Int) -> [String] {
        [
            LedgerLog.sessionMeta(creator: creator, at: "2026-11-30T00:00:00Z"),
            LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z",
                                 total: Usage(input: tokens, total: tokens), last: Usage(input: tokens, total: tokens)),
        ]
    }

    @Test func aRolloutBelongsToTheAccountThatCreatedIt() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.makeCodexAccount(".codex-work", accountID: "acct-work")
        // A second home signed in to the same Codex account as .codex, with its own sessions folder.
        machine.makeCodexAccount(".codex-zbak", refreshToken: "shared-refresh", accountID: "acct-main")
        machine.writeLog(rollout(creator: "acct-work", tokens: 1), to: ".codex/sessions/2026/11/30/rollout-1.jsonl")
        machine.writeLog(rollout(creator: "acct-gone", tokens: 2), to: ".codex-work/archived_sessions/rollout-2.jsonl")
        machine.writeLog(rollout(creator: "acct-main", tokens: 4), to: ".codex-zbak/sessions/2026/11/30/rollout-3.jsonl")
        machine.writeLog(rollout(creator: "acct-main", tokens: 8), to: ".codex/sessions/2026/11/30/rollout-4.jsonl")
        machine.writeLog(rollout(creator: nil, tokens: 16), to: ".codex/sessions/2026/11/30/rollout-5.jsonl")

        let ledger = await machine.readLedger(engine())

        // .codex: its own account's rollout (8) and one naming no creator, from its folder (16).
        #expect(ledger.usage(account: machine.path(".codex"), period: .today).tokenUsage == 0)
        #expect(ledger.usage(account: machine.path(".codex"), period: .last7Days).tokenUsage == 24)
        // .codex-work: created by it though stored under .codex (1), and an unknown
        // creator in its own archived folder (2).
        #expect(ledger.usage(account: machine.path(".codex-work"), period: .last7Days).tokenUsage == 3)
        // Two homes hold acct-main: the rollout goes to the one whose folder holds it.
        #expect(ledger.usage(account: machine.path(".codex-zbak"), period: .last7Days).tokenUsage == 4)
    }
}
