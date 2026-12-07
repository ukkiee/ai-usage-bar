import Foundation
import Testing
@testable import UsageCore

/// Logs on a fake machine for the table and chart suites: two Accounts, one
/// with an Unpriced Model, lines on each period boundary.
///
/// Prices are the measured entries (spec 8): claude-opus-5-5 input 4e-6,
/// output 2e-5; gpt-6.2-astra input 8e-6, output 4e-5; codex-auto-review has
/// none, so it is an Unpriced Model.
struct TokenLogs {
    /// 2026-12-01 12:00 in Seoul, a Tuesday.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))
    static let seoul = TimeZone(identifier: "Asia/Seoul")!

    func engine() -> UsageEngine {
        UsageEngine(environment: machine.environment, priceTable: PriceTableSource(bundled: Fixture.data("prices-measured.json")))
    }

    /// claude:
    ///   12-01 00:00:01  input 1,000 + output 2,000 = 3,000    $0.044
    ///   11-30 23:59:59  output 10,000                         $0.20
    ///   11-02 (30th)    input 100,000                         $0.40
    ///   11-01 (31st)    input 1,000,000, in no period
    func writeClaudeLogs() {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([
            LedgerLog.claude(id: "a", request: "ra", session: "s", at: "2026-11-30T15:00:01Z", input: 1_000, output: 2_000),
            LedgerLog.claude(id: "b", request: "rb", session: "s", at: "2026-11-30T14:59:59Z", output: 10_000),
            LedgerLog.claude(id: "c", request: "rc", session: "s", at: "2026-11-02T03:00:00Z", input: 100_000),
            LedgerLog.claude(id: "d", request: "rd", session: "s", at: "2026-11-01T03:00:00Z", input: 1_000_000),
        ], to: ".claude/projects/-w/s.jsonl")
    }

    /// codex:
    ///   11-28  codex-auto-review 2,000 tokens, unpriced
    ///   12-01  gpt-6.2-astra input 1,000 + output 500 = 1,500  $0.028
    func writeCodexLogs() {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-28T03:00:00Z"),
            LedgerLog.turnContext(model: "codex-auto-review", at: "2026-11-28T03:00:01Z"),
            LedgerLog.tokenCount(at: "2026-11-28T03:00:02Z", total: .init(input: 2_000, total: 2_000), last: .init(input: 2_000, total: 2_000)),
            LedgerLog.turnContext(model: "gpt-6.2-astra", at: "2026-12-01T01:00:00Z"),
            LedgerLog.tokenCount(at: "2026-12-01T01:00:01Z", total: .init(input: 3_000, output: 500, total: 3_500), last: .init(input: 1_000, output: 500, total: 1_500)),
        ], to: ".codex/sessions/2026/11/28/rollout-a.jsonl")
    }

    func readPanel(_ engine: UsageEngine? = nil, chartUnit: ChartUnit = .cost) async -> PanelModel {
        let engine = engine ?? self.engine()
        await engine.refresh()
        return PanelModel(snapshot: await engine.waitForTokenLedger(), now: machine.clock.now(), timeZone: Self.seoul, chartUnit: chartUnit)
    }
}

/// The token and API-Equivalent Cost table under the Account blocks (spec 4.8,
/// AC-17, AC-18, AC-23), built from a snapshot the fake engine read from logs.
@Suite struct TokenTableTests {
    let logs = TokenLogs()
    var machine: FakeMachine { logs.machine }
    static let seoul = TokenLogs.seoul

    func engine() -> UsageEngine { logs.engine() }
    func writeClaudeLogs() { logs.writeClaudeLogs() }
    func writeCodexLogs() { logs.writeCodexLogs() }
    func readPanel(_ engine: UsageEngine? = nil) async -> PanelModel { await logs.readPanel(engine) }

    static func texts(_ row: PanelTokenRow?) -> [String] {
        (row?.cells ?? []).flatMap { [$0.tokens, $0.cost] }
    }

    // MARK: Rows and periods (AC-17, AC-18)

    @Test func eachShownAccountHasARowOfTokensOverCostForTodaySevenAndThirtyDays() async throws {
        writeClaudeLogs()
        writeCodexLogs()

        let table = try #require(await readPanel().tokenTable)

        #expect(PanelTokenTable.title == "토큰 · API 환산 금액")
        #expect(PanelTokenTable.columns == ["오늘", "7일", "30일"])
        #expect(table.rows.map(\.name) == ["claude", "codex"])
        // 12-01 00:00:01 counts today; 11-30 23:59:59 from 7 days; 11-02 only in
        // 30 days; 11-01 nowhere.
        #expect(Self.texts(table.rows[0]) == ["3.0K", "$0.04", "13.0K", "$0.24", "113K", "$0.64"])
        #expect(Self.texts(table.rows[1]) == ["1.5K", "$0.03", "3.5K", "$0.03+", "3.5K", "$0.03+"])
    }

    @Test func aTotalRowAddsUpTheShownAccountsOnlyWhenTwoOrMoreAreShown() async throws {
        writeClaudeLogs()
        writeCodexLogs()

        let both = try #require(await readPanel().tokenTable)
        #expect(PanelTokenTable.totalName == "합계")
        #expect(Self.texts(both.total) == ["4.5K", "$0.07", "16.5K", "$0.27+", "117K", "$0.67+"])

        try SettingsStore(environment: machine.environment).save(AppSettings(accounts: [machine.path(".codex"): AccountSettings(isHidden: true)]))
        let one = try #require(await readPanel().tokenTable)
        #expect(one.rows.map(\.name) == ["claude"])
        #expect(one.total == nil)
    }

    // MARK: First read (AC-23)

    @Test func untilTheFirstReadOfTheLogsEndsTheTableSaysTheLogsAreBeingRead() async throws {
        writeClaudeLogs()
        let engine = engine()

        let restored = PanelModel(snapshot: await engine.restore(), now: machine.clock.now(), timeZone: Self.seoul)
        #expect(restored.tokenReadingText == "토큰 기록을 읽는 중…")
        #expect(restored.tokenTable == nil)

        let read = await readPanel(engine)
        #expect(read.tokenReadingText == nil)
        #expect(read.tokenTable != nil)
    }

    @Test func withNoAccountShownThereIsNoTableAndNothingBeingRead() {
        let panel = PanelModel(snapshot: Snapshot(isReadingTokenLedger: true), now: machine.clock.now(), timeZone: Self.seoul)

        #expect(panel.tokenReadingText == nil)
        #expect(panel.tokenTable == nil)
    }

    // MARK: Footnote (AC-17)

    @Test func theFootnoteShowsWhenSomeCellEndsInAPlus() async throws {
        writeClaudeLogs()
        writeCodexLogs()

        let table = try #require(await readPanel().tokenTable)

        #expect(table.footnote == "+ 단가를 모르는 모델의 토큰은 금액에 넣지 않음")
    }

    @Test func withEveryModelPricedThereIsNoFootnote() async throws {
        writeClaudeLogs()

        let table = try #require(await readPanel().tokenTable)

        #expect(table.rows.flatMap(\.cells).allSatisfy { !$0.cost.hasSuffix("+") })
        #expect(table.footnote == nil)
    }
}

/// Each Account's count stops at Int.max; adding two such Accounts for the
/// total row or a chart bar must not stop the app.
@Suite struct TokenSumLimitTests {
    static func panel(unit: ChartUnit) -> PanelModel {
        let today = LedgerDay(year: 2026, month: 12, day: 1)
        let near = Int.max - 1
        let counts = TokenCounts(input: near, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: near)
        let homes = ["/home/.claude", "/home/.claude-sub"]
        var rows: [LedgerKey: TokenCounts] = [:]
        for home in homes { rows[LedgerKey(account: home, day: today, model: "unpriced-model")] = counts }
        let accounts = homes.map { AccountSnapshot(provider: .claude, home: $0, name: ($0 as NSString).lastPathComponent, isDefault: $0 == homes[0]) }
        let snapshot = Snapshot(accounts: accounts, tokenLedger: TokenLedger(today: today, rows: rows))
        return PanelModel(snapshot: snapshot, now: PanelModelTests.nine, timeZone: TokenLogs.seoul, chartUnit: unit)
    }

    @Test func theTotalRowOfTwoAccountsNearTheLimitStopsAtTheLimit() throws {
        let total = try #require(Self.panel(unit: .cost).tokenTable?.total)

        #expect(total.cells.map(\.tokens) == Array(repeating: NumberFormat.tokens(Int.max), count: 3))
    }

    @Test func aChartBarOfTwoAccountsNearTheLimitStopsAtTheLimit() throws {
        let chart = try #require(Self.panel(unit: .tokens).usageChart)

        #expect(chart.peakText == "하루 최고 " + NumberFormat.tokens(Int.max))
        #expect(chart.bars.last?.share == 1)
    }
}
