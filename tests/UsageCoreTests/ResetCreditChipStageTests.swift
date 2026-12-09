import Foundation
import Testing
@testable import UsageCore

/// The chip's colour step (reset-highlight spec 4.2, AC-2, AC-3, AC-9, AC-10):
/// the step of the earliest-expiring live credit, green when none expires,
/// and no step (the default text colour) when the expiries are not known.
/// Expected steps come from the spec's table: under 72 hours red, under 168
/// orange, under 336 yellow, else or no expiry green.
@Suite(.timeLimit(.minutes(1))) struct ResetCreditChipStageTests {
    let machine = FakeMachine()
    var now: Date { FakeMachine.sampleMoment }

    func minutes(_ count: Int) -> Date { now.addingTimeInterval(TimeInterval(count * 60)) }

    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    func line(_ snapshot: Snapshot) throws -> PanelResetCredits {
        try #require(machine.panel(snapshot).accounts.first?.resetCreditLine)
    }

    /// A Claude account whose grants end at `ending`, one reset each.
    func claudeSnapshot(ending: [(id: String, kind: String, at: Date)]) async -> Snapshot {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.installClaude()
        let grants = ending.map { #"{"id":"\#($0.id)","type":"\#($0.kind)","resets_left":1,"usable_now":true,"ends_at":"\#(Self.iso($0.at))"}"# }
        machine.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":["# + grants.joined(separator: ",") + "]}}"))
        return await UsageEngine(environment: machine.environment).refresh()
    }

    /// A Codex account whose usage answer counts `count` credits.
    func codexEngine(count: Int) -> UsageEngine {
        machine.makeCodexAccount(".codex", token: "cx")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": count]])))
        return UsageEngine(environment: machine.environment)
    }

    func replyList(expiring: [Date?]) {
        let credits: [[String: Any]] = expiring.enumerated().map { index, expiry in
            ["id": "credit-\(index)", "status": "available", "expires_at": expiry.map(Self.iso) ?? NSNull()]
        }
        machine.http.reply(to: Credits.codexList, body: try! JSONSerialization.data(withJSONObject: ["credits": credits]))
    }

    /// A Codex account whose list, read at the first refresh, holds one
    /// available credit per expiry; its popover is opened after, using that list.
    func codexSnapshot(expiring: [Date?], count: Int? = nil) async -> Snapshot {
        let engine = codexEngine(count: count ?? expiring.count)
        replyList(expiring: expiring)
        await engine.refresh()
        return await engine.loadResetCredits(machine.path(".codex"))
    }

    /// Claude's weekly grant 45 hours out and a Fable grant 3 months out (AC-2).
    @Test func claudesChipTakesItsEarliestGrant() async throws {
        let snapshot = await claudeSnapshot(ending: [("fable", "full", minutes(90 * 24 * 60)), ("weekly", "weekly", minutes(45 * 60))])
        #expect(try line(snapshot).chipLevel == .red)
    }

    /// A Codex credit 10 days out and one that never expires (AC-2).
    @Test func codexsChipTakesItsEarliestCreditOverOneThatNeverExpires() async throws {
        let snapshot = await codexSnapshot(expiring: [nil, minutes(10 * 24 * 60)])
        #expect(try line(snapshot).chipLevel == .yellow)
    }

    @Test func aChipWhoseCreditsNeverExpireIsGreen() async throws {
        let snapshot = await codexSnapshot(expiring: [nil, nil])
        #expect(try line(snapshot).chipLevel == .green)
    }

    /// The earliest grant passing its `ends_at` leaves the line, and the
    /// chip takes the next one's step on the same snapshot (AC-2).
    @Test func aGrantThatEndsHandsTheChipToTheNextGrant() async throws {
        let snapshot = await claudeSnapshot(ending: [("weekly", "weekly", minutes(30)), ("full", "full", minutes(100 * 60))])
        #expect(try line(snapshot).chipLevel == .red)
        machine.clock.advance(by: 31 * 60)
        #expect(try line(snapshot).chipLevel == .orange)
    }

    /// The same snapshot drawn 72 hours 1 minute and 71 hours 59 minutes
    /// before the earliest credit expires (AC-9).
    @Test func theChipMovesWithTheClockOnTheSameSnapshot() async throws {
        let snapshot = await codexSnapshot(expiring: [minutes(72 * 60 + 1), nil])
        #expect(try line(snapshot).chipLevel == .orange)
        machine.clock.advance(by: 2 * 60)
        #expect(try line(snapshot).chipLevel == .red)
    }

    /// A list no read has brought in yet: the refresh does not get one, as
    /// its list request fails (AC-3).
    @Test func aCodexChipBeforeItsListIsReadHasNoStep() async throws {
        let engine = codexEngine(count: 2)
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())
        let line = try line(await engine.refresh())
        #expect(line.chipText == "2회 사용 가능")
        #expect(line.isChipEnabled)
        #expect(line.chipLevel == nil)
    }

    /// The popover's read failed and no list came before it (AC-3).
    @Test func aCodexChipWhoseFirstReadFailedHasNoStep() async throws {
        let engine = codexEngine(count: 2)
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())
        await engine.refresh()
        let line = try line(await engine.loadResetCredits(machine.path(".codex")))
        #expect(line.statusText == PanelResetCredits.failedText)
        #expect(line.chipLevel == nil)
    }

    /// The usage answer counts two, the list holds none (AC-3).
    @Test func aCountWithAnEmptyListHasNoStep() async throws {
        let line = try line(await codexSnapshot(expiring: [], count: 2))
        #expect(line.chipText == "2회 사용 가능")
        #expect(line.rows.isEmpty)
        #expect(line.chipLevel == nil)
    }

    /// "0회" stays the dimmed chip with no colour, even with a list (AC-3).
    @Test func noneLeftHasNoStep() async throws {
        let line = try line(await codexSnapshot(expiring: [minutes(60)], count: 0))
        #expect(line.chipText == "0회")
        #expect(!line.isChipEnabled)
        #expect(line.chipLevel == nil)
    }

    /// The chip's spoken name is "한도 재설정 N회 사용 가능" whatever its step,
    /// or none (AC-10).
    @Test func theSpokenNameDoesNotChangeWithTheStep() async throws {
        let staged = try line(await codexSnapshot(expiring: [minutes(45 * 60), nil]))
        #expect(staged.chipLevel == .red)
        #expect(staged.accessibilityLabel == "한도 재설정 2회 사용 가능")
        let unknown = try line(await codexSnapshot(expiring: [], count: 2))
        #expect(unknown.chipLevel == nil)
        #expect(unknown.accessibilityLabel == "한도 재설정 2회 사용 가능")
    }
}
