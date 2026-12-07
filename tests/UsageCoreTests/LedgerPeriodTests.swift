import Foundation
import Testing
@testable import UsageCore

/// Dates and periods (AC-18): an event's date is its local date in the system
/// time zone (Asia/Seoul here), and the ledger keeps 31 dates.
@Suite struct LedgerPeriodTests {
    /// 2026-12-01 12:00 in Seoul.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    func engine() -> UsageEngine { UsageEngine(environment: machine.environment) }

    func line(_ id: String, at time: String, _ tokens: Int) -> String {
        LedgerLog.claude(id: id, request: "req-" + id, session: "s", at: time, input: tokens)
    }

    @Test func eachEventCountsInThePeriodsItsLocalDateFallsIn() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([
            line("a", at: "2026-11-30T15:00:01Z", 1),                       // 12-01 00:00:01
            line("b", at: "2026-11-30T14:59:59Z", 2),                       // 11-30 23:59:59
            line("c", at: "2026-11-25T03:00:00Z", 4),                       // 11-25, the 7th date back
            line("d", at: "2026-11-24T03:00:00Z", 8),                       // 11-24, the 8th
            line("e", at: "2026-11-01T15:00:00Z", 16),                      // 11-02 00:00:00, the 30th
            line("f", at: "2026-11-01T14:59:59Z", 32),                      // 11-01 23:59:59, the 31st
            line("g", at: "2026-10-31T03:00:00Z", 64),                      // 10-31, outside 31 dates
        ], to: ".claude/projects/-w/s.jsonl")

        let ledger = await machine.readLedger(engine())
        let account = machine.path(".claude")

        #expect(ledger.today == LedgerDay(year: 2026, month: 12, day: 1))
        #expect(ledger.usage(account: account, period: .today).tokenUsage == 1)
        #expect(ledger.usage(account: account, period: .last7Days).tokenUsage == 7)
        #expect(ledger.usage(account: account, period: .last30Days).tokenUsage == 31)
        // 11-01 is in no period yet still kept; 10-31 is not kept at all.
        #expect(ledger.days(account: account).map(\.description) == ["2026-11-01", "2026-11-02", "2026-11-24", "2026-11-25", "2026-11-30", "2026-12-01"])
    }

    @Test func aRolloutRunningSinceBeforeTheKeptDatesStillCountsOnlyWhatItAddedLately() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-10-20T00:00:00Z"),
            LedgerLog.turnContext(model: "gpt-a", at: "2026-10-20T00:00:01Z"),
            LedgerLog.tokenCount(at: "2026-10-20T00:00:02Z",
                                 total: .init(input: 100, total: 100), last: .init(input: 100, total: 100)),
            // 2026-11-30 in Seoul: the total grew by 30.
            LedgerLog.tokenCount(at: "2026-11-30T03:00:00Z",
                                 total: .init(input: 130, total: 130), last: .init(input: 999, total: 999)),
        ], to: ".codex/sessions/2026/10/20/rollout-old.jsonl")

        let ledger = await machine.readLedger(engine())

        #expect(ledger.usage(account: machine.path(".codex"), period: .last30Days) == TokenCounts(input: 30, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: 30))
        #expect(ledger.days(account: machine.path(".codex")).map(\.description) == ["2026-11-30"])
    }

    @Test func whenTheDayTurnsTheOldestDateLeavesTheLedger() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([
            line("f", at: "2026-11-01T14:59:59Z", 32),                      // 11-01, the 31st date back
            line("a", at: "2026-11-30T15:00:01Z", 1),                       // 12-01
        ], to: ".claude/projects/-w/s.jsonl")
        let engine = engine()
        _ = await machine.readLedger(engine)

        machine.clock.set(iso("2026-12-01T15:00:00Z"))                      // 12-02 00:00 in Seoul
        let ledger = await engine.refresh().tokenLedger!

        #expect(ledger.today == LedgerDay(year: 2026, month: 12, day: 2))
        #expect(ledger.days(account: machine.path(".claude")).map(\.description) == ["2026-12-01"])
        #expect(ledger.usage(account: machine.path(".claude"), period: .today).tokenUsage == 0)
        #expect(ledger.usage(account: machine.path(".claude"), period: .last7Days).tokenUsage == 1)
    }
}
