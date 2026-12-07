import Foundation
import Testing
@testable import UsageCore

/// The Usage Chart under the token table (spec 4.8, AC-19): 30 bars, one per
/// local date up to today, each the sum over the shown Accounts. Logs and
/// prices are `TokenLogs`'s.
@Suite struct UsageChartTests {
    let logs = TokenLogs()

    func bar(_ chart: PanelUsageChart, _ day: String) -> PanelChartBar? {
        chart.bars.first { $0.id == day }
    }

    @Test func thirtyBarsRunFromTheThirtiethDateBackToTodayEachTheShownAccountsSum() async throws {
        logs.writeClaudeLogs()
        logs.writeCodexLogs()

        let chart = try #require(await logs.readPanel().usageChart)

        #expect(chart.bars.count == 30)
        #expect(chart.bars.first?.id == "2026-11-02")
        #expect(chart.bars.last?.id == "2026-12-01")
        // claude $0.044 + codex $0.028 today; codex alone, unpriced, on 11-28.
        #expect(bar(chart, "2026-12-01")?.hoverText == "12. 1. (화) · $0.07")
        #expect(bar(chart, "2026-11-30")?.hoverText == "11. 30. (월) · $0.20")
        #expect(bar(chart, "2026-11-28")?.hoverText == "11. 28. (토) · $0.00+")
        #expect(bar(chart, "2026-11-27")?.hoverText == "11. 27. (금) · $0.00")
        #expect(bar(chart, "2026-11-02")?.hoverText == "11. 2. (월) · $0.40")
    }

    @Test func barsAreDrawnAgainstTheHighestDayWhichTheChartNamesBelow() async throws {
        logs.writeClaudeLogs()
        logs.writeCodexLogs()

        let chart = try #require(await logs.readPanel().usageChart)

        // 11-02's $0.40 is the highest; 11-01's larger day is outside the 30.
        #expect(chart.peakText == "하루 최고 $0.40")
        #expect(bar(chart, "2026-11-02")?.share == 1)
        #expect(abs((bar(chart, "2026-11-30")?.share ?? 0) - 0.5) < 1e-9)
        #expect(bar(chart, "2026-11-27")?.share == 0)
    }

    @Test func everySeventhDateFromTheFirstBarIsLabelledOnTheAxis() async throws {
        logs.writeClaudeLogs()

        let chart = try #require(await logs.readPanel().usageChart)

        #expect(chart.bars.compactMap(\.axisLabel) == ["11. 2.", "11. 9.", "11. 16.", "11. 23.", "11. 30."])
        #expect(chart.bars[7].axisLabel == "11. 9.")
    }

    // MARK: Units

    @Test func theChartShowsAPIEquivalentCostUnlessTokensArePicked() async throws {
        logs.writeClaudeLogs()
        let engine = logs.engine()
        await engine.refresh()

        let chart = try #require(PanelModel(snapshot: await engine.waitForTokenLedger(), now: logs.machine.clock.now(), timeZone: TokenLogs.seoul).usageChart)

        #expect(chart.unit == .cost)
        #expect(chart.title == "최근 30일 · 하루 API 환산 금액")
        #expect(ChartUnit.allCases.map(\.label) == ["금액", "토큰"])
    }

    @Test func inTokensEachBarIsTheShownAccountsTokenUsageThatDay() async throws {
        logs.writeClaudeLogs()
        logs.writeCodexLogs()

        let chart = try #require(await logs.readPanel(chartUnit: .tokens).usageChart)

        #expect(chart.unit == .tokens)
        #expect(chart.title == "최근 30일 · 하루 토큰")
        #expect(bar(chart, "2026-12-01")?.hoverText == "12. 1. (화) · 4.5K")
        #expect(bar(chart, "2026-11-28")?.hoverText == "11. 28. (토) · 2.0K")
        #expect(chart.peakText == "하루 최고 100K")
        #expect(abs((bar(chart, "2026-11-30")?.share ?? 0) - 0.1) < 1e-9)
    }

    @Test func withNoTokensEveryBarIsFlatAndTheHighestDayIsZero() async throws {
        logs.machine.makeClaudeAccount(".claude")

        let panel = await logs.readPanel()
        let chart = try #require(panel.usageChart)
        let tokens = try #require(await logs.readPanel(chartUnit: .tokens).usageChart)

        #expect(chart.bars.count == 30)
        #expect(chart.bars.allSatisfy { $0.share == 0 })
        #expect(chart.peakText == "하루 최고 $0.00")
        #expect(tokens.peakText == "하루 최고 0")
        #expect(panel.tokenTable?.rows.first?.cells.flatMap { [$0.tokens, $0.cost] } == ["0", "$0.00", "0", "$0.00", "0", "$0.00"])
    }

    // MARK: The saved unit (AC-19)

    var store: SettingsStore { SettingsStore(environment: logs.machine.environment) }

    func writeSettingsFile(_ text: String) throws {
        try FileManager.default.createDirectory(atPath: logs.machine.environment.stateDirectory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: store.path))
    }

    @Test func thePickedUnitIsSavedAndReadBackAfterARestart() throws {
        #expect(store.load().chartUnit == .cost)

        var settings = store.load()
        settings.order = ["/a", "/b"]
        settings.chartUnit = .tokens
        try store.save(settings)

        // A new store reads the file afresh, as the app does on its next launch.
        let reread = SettingsStore(environment: logs.machine.environment).load()
        #expect(reread.chartUnit == .tokens)
        #expect(reread.order == ["/a", "/b"])
    }

    @Test func aSettingsFileFromBeforeTheChartHadAUnitLoadsAsCost() throws {
        try writeSettingsFile(#"{"order": ["/a"]}"#)
        #expect(store.load().chartUnit == .cost)
        #expect(store.load().order == ["/a"])
    }

    @Test func anUnknownUnitFallsBackToCostWithoutLosingTheRestOfTheSettings() throws {
        try writeSettingsFile(#"{"chartUnit": "bars", "order": ["/a"]}"#)
        #expect(store.load().chartUnit == .cost)
        #expect(store.load().order == ["/a"])
    }

    @Test func aHiddenAccountIsLeftOutOfEveryBar() async throws {
        logs.writeClaudeLogs()
        logs.writeCodexLogs()
        try SettingsStore(environment: logs.machine.environment).save(AppSettings(accounts: [logs.machine.path(".codex"): AccountSettings(isHidden: true)]))

        let chart = try #require(await logs.readPanel().usageChart)

        #expect(bar(chart, "2026-12-01")?.hoverText == "12. 1. (화) · $0.04")
        #expect(bar(chart, "2026-11-28")?.hoverText == "11. 28. (토) · $0.00")
        let tokens = try #require(await logs.readPanel(chartUnit: .tokens).usageChart)
        #expect(bar(tokens, "2026-12-01")?.hoverText == "12. 1. (화) · 3.0K")
    }
}

extension UsageChartTests {
    /// One Account's ledger with `tokens` of a model no price table names, on one date.
    static func unpricedPanel(tokens: Int, unit: ChartUnit) -> PanelModel {
        let today = LedgerDay(year: 2026, month: 12, day: 1)
        var rows: [LedgerKey: TokenCounts] = [:]
        if tokens > 0 {
            rows[LedgerKey(account: "/home/.claude", day: LedgerDay(year: 2026, month: 11, day: 28), model: "unpriced-model")] =
                TokenCounts(input: tokens, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: tokens)
        }
        let account = AccountSnapshot(provider: .claude, home: "/home/.claude", name: "claude", isDefault: true)
        let snapshot = Snapshot(accounts: [account], tokenLedger: TokenLedger(today: today, rows: rows))
        return PanelModel(snapshot: snapshot, now: PanelModelTests.nine, timeZone: TokenLogs.seoul, chartUnit: unit)
    }

    /// The highest day is a lower bound when only an Unpriced Model was used:
    /// the line under the chart keeps the "+" its bar's hover shows.
    @Test func aHighestDayOfUnpricedTokensOnlyKeepsItsPlus() throws {
        let chart = try #require(Self.unpricedPanel(tokens: 5_000, unit: .cost).usageChart)

        #expect(bar(chart, "2026-11-28")?.hoverText == "11. 28. (토) · $0.00+")
        #expect(chart.peakText == "하루 최고 $0.00+")
    }

    @Test func withNoUseAtAllTheHighestDayHasNoPlus() throws {
        let chart = try #require(Self.unpricedPanel(tokens: 0, unit: .cost).usageChart)

        #expect(chart.peakText == "하루 최고 $0.00")
    }

    @Test func inTokensTheHighestDayHasNoPlus() throws {
        let chart = try #require(Self.unpricedPanel(tokens: 5_000, unit: .tokens).usageChart)

        #expect(chart.peakText == "하루 최고 5.0K")
    }
}
