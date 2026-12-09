import Foundation
import Testing
@testable import UsageCore

/// Each popover row's expiry stage (reset-highlight spec 4.1, AC-1, AC-4, AC-9,
/// AC-10). Expected stages come from the spec's table: under 72 hours red,
/// under 168 orange, under 336 yellow, else or no expiry green, past red.
@Suite(.timeLimit(.minutes(1))) struct ResetCreditRowStageTests {
    let machine = FakeMachine()
    var now: Date { FakeMachine.sampleMoment }

    func minutes(_ count: Int) -> Date { now.addingTimeInterval(TimeInterval(count * 60)) }

    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// A Codex account whose list holds one available credit per expiry, read
    /// at the first refresh, with its popover opened after (which uses that list).
    func codexSnapshot(expiring: [Date?]) async -> Snapshot {
        machine.makeCodexAccount(".codex", token: "cx")
        let credits: [[String: Any]] = expiring.enumerated().map { index, expiry in
            ["id": "credit-\(index)", "status": "available", "expires_at": expiry.map(Self.iso) ?? NSNull()]
        }
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": expiring.count]])))
        machine.http.reply(to: Credits.codexList, body: try! JSONSerialization.data(withJSONObject: ["credits": credits]))
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        return await engine.loadResetCredits(machine.path(".codex"))
    }

    func rows(_ snapshot: Snapshot) throws -> [PanelResetCreditRow] {
        try #require(machine.panel(snapshot).accounts.first?.resetCreditLine).rows
    }

    static let bounds: [(minutesLeft: Int, level: UsageLevel)] = [
        (4319, .red), (4320, .orange),
        (10079, .orange), (10080, .yellow),
        (20159, .yellow), (20160, .green),
        (-1, .red),
    ]

    /// 71h59m, 72h, 167h59m, 168h, 335h59m, 336h, and a minute past expiry.
    @Test(arguments: bounds)
    func theStageFollowsTheTimeLeftUntilExpiry(minutesLeft: Int, level: UsageLevel) async throws {
        let rows = try rows(await codexSnapshot(expiring: [minutes(minutesLeft)]))
        #expect(rows.map(\.level) == [level])
    }

    @Test func aCreditThatNeverExpiresIsGreen() async throws {
        let rows = try rows(await codexSnapshot(expiring: [nil]))
        #expect(rows.map(\.level) == [.green])
    }

    /// Codex rows take their own credit's `expires_at`, a past one included.
    @Test func eachCodexRowTakesItsOwnCreditsStage() async throws {
        let rows = try rows(await codexSnapshot(expiring: [nil, minutes(10 * 24 * 60), minutes(-60), minutes(100 * 60)]))
        #expect(rows.map(\.id) == ["credit-2", "credit-3", "credit-1", "credit-0"])
        #expect(rows.map(\.level) == [.red, .orange, .yellow, .green])
    }

    /// Claude rows take their own grant's `ends_at`.
    @Test func eachClaudeRowTakesItsOwnGrantsStage() async throws {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.installClaude()
        func grant(_ id: String, _ kind: String, endsInHours hours: Int) -> String {
            #"{"id":"\#(id)","type":"\#(kind)","resets_left":1,"usable_now":true,"ends_at":"\#(Self.iso(minutes(hours * 60)))"}"#
        }
        let grants = [grant("fable", "full", endsInHours: 90 * 24), grant("weekly", "weekly", endsInHours: 45), grant("session", "session", endsInHours: 200), grant("full", "full", endsInHours: 100)]
        machine.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":["# + grants.joined(separator: ",") + "]}}"))
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let rows = try rows(snapshot)
        #expect(rows.map(\.id) == ["weekly", "full", "session", "fable"])
        #expect(rows.map(\.level) == [.red, .orange, .yellow, .green])
    }

    /// The same snapshot drawn a minute either side of 72 hours left (AC-9).
    @Test func theStageMovesWithTheClockOnTheSameSnapshot() async throws {
        let snapshot = await codexSnapshot(expiring: [minutes(72 * 60 + 1)])
        #expect(try rows(snapshot).map(\.level) == [.orange])
        machine.clock.advance(by: 2 * 60)
        #expect(try rows(snapshot).map(\.level) == [.red])
    }

    /// The spoken name holds the number, kind, expiry and time left and says
    /// nothing of the stage (AC-10). The clock reads 2026-12-01 18:14 in Seoul.
    @Test func theSpokenNameDoesNotChangeWithTheStage() async throws {
        let rows = try rows(await codexSnapshot(expiring: [minutes(45 * 60), minutes(10 * 24 * 60), nil]))
        #expect(rows.map(\.level) == [.red, .yellow, .green])
        #expect(rows.map(\.accessibilityLabel) == [
            "1, 전체 재설정, 12월 3일 15:14까지, 1일 21시간 남음",
            "2, 전체 재설정, 12월 11일 18:14까지, 10일 남음",
            "3, 전체 재설정, 만료 없음",
        ])
    }
}
