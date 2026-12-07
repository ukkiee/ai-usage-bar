import Foundation
import Testing
@testable import UsageCore

/// Dates are the system time zone's (spec 4.5, AC-18, AC-19). When the user
/// changes it while the app runs, the next update splits every kept event by
/// the new local calendar, as a ledger read afresh in that zone would.
@Suite(.timeLimit(.minutes(1))) struct LedgerTimeZoneTests {
    /// 2026-12-01 12:00 in Seoul, 03:00 in UTC.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    typealias Usage = LedgerLog.Usage

    var claude: String { machine.path(".claude") }
    var codex: String { machine.path(".codex") }

    /// 2026-11-30 15:30 UTC: 12-01 00:30 in Seoul, still 11-30 in UTC.
    func writeLogs() {
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog([LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T15:30:00Z", input: 1)],
                         to: ".claude/projects/-w/a.jsonl")
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T15:29:00Z"),
            LedgerLog.tokenCount(at: "2026-11-30T15:30:00Z", total: Usage(input: 2, total: 2), last: Usage(input: 2, total: 2)),
        ], to: ".codex/sessions/2026/11/30/rollout-a.jsonl")
    }

    var sources: [LedgerSource] { [.claude(claude), .codex(codex, accountID: "acct-main")] }

    @Test func eventsAlreadyCountedMoveToTheirDateInTheNewTimeZone() async {
        writeLogs()
        let reader = TokenLedgerReader()
        let seoul = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(seoul.today == LedgerDay(year: 2026, month: 12, day: 1))
        #expect(seoul.usage(account: claude, period: .today).tokenUsage == 1)
        #expect(seoul.usage(account: codex, period: .today).tokenUsage == 2)

        let utc = await reader.update(sources, environment: machine.environment(timeZone: "UTC"))
        let fresh = await TokenLedgerReader().update(sources, environment: machine.environment(timeZone: "UTC"))

        #expect(utc == fresh)
        #expect(utc.days(account: claude) == [LedgerDay(year: 2026, month: 11, day: 30)])
        #expect(utc.days(account: codex) == [LedgerDay(year: 2026, month: 11, day: 30)])
        #expect(utc.usage(account: claude, period: .today).tokenUsage == 0)
        #expect(utc.usage(account: claude, period: .last7Days).tokenUsage == 1)
        #expect(utc.usage(account: codex, period: .today).tokenUsage == 0)

        // And back: the Seoul ledger again, nothing counted twice.
        let back = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(back == seoul)
    }

    /// The engine asks the environment for the zone on every refresh, so a
    /// zone that changes under it (the live one follows the system) is followed.
    @Test func theEngineFollowsAZoneThatChangesBetweenRefreshes() async throws {
        writeLogs()
        let zone = ZoneSwitch("Asia/Seoul")
        var environment = machine.environment
        environment.timeZoneSource = { zone.current }
        let engine = UsageEngine(environment: environment)
        let before = await machine.readLedger(engine)
        #expect(before.usage(account: claude, period: .today).tokenUsage == 1)

        zone.set("UTC")
        let after = try #require(await engine.refresh().tokenLedger)
        #expect(after.today == LedgerDay(year: 2026, month: 12, day: 1))
        #expect(after.usage(account: claude, period: .today).tokenUsage == 0)
        #expect(after.usage(account: codex, period: .today).tokenUsage == 0)
        #expect(after.usage(account: claude, period: .last7Days).tokenUsage == 1)

        let chart = try #require(PanelModel(snapshot: await engine.refresh(), now: machine.clock.now(), timeZone: zone.current, chartUnit: .tokens).usageChart)
        #expect(chart.bars.last?.id == "2026-12-01")
        #expect(chart.bars.first { $0.id == "2026-11-30" }?.share == 1)
        #expect(chart.bars.last?.share == 0)
    }
}

final class ZoneSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var zone: TimeZone

    init(_ identifier: String) { zone = TimeZone(identifier: identifier)! }

    var current: TimeZone { lock.withLock { zone } }
    func set(_ identifier: String) { lock.withLock { zone = TimeZone(identifier: identifier)! } }
}
