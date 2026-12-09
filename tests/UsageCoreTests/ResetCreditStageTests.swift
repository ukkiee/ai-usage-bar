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
    /// by opening its popover.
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
}
