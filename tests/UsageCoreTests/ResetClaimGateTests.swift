import Foundation
import Observation
import Testing
@testable import UsageCore

/// The gate a claim passes right before it is sent (spec 4.15): it goes out
/// only on the login the folder holds at that moment, only to the owner the
/// dialog named, only while the grant is still live, and never while that
/// owner has another claim with no known result or one still being followed up.
@Suite(.timeLimit(.minutes(1))) struct ResetClaimGateTests {
    static let otherOrganization = "other-org"
    static let otherProfile = Credits.json(#"{"organization":{"uuid":"other-org"}}"#)
    static let otherClaim = "https://api.anthropic.com/api/organizations/other-org/reset_rate_limits"
    static let notSent = "재설정하지 못했어요. 다시 시도해 주세요."
    static let pending = "확인 중인 재설정이 있어요. 아무것도 보내지 않았어요."
    /// One grant of three resets that never ends, so it outlives the days a test moves on.
    static let lastingGrant = Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"free_reset_oct_2026","type":"weekly","resets_left":3,"usable_now":true}]}}"#)

    func line(_ machine: FakeMachine, _ snapshot: Snapshot, _ id: String) -> PanelResetCredits? {
        machine.panel(snapshot).accounts.first { $0.id == id }?.resetCreditLine
    }

    // MARK: the login on disk as the claim goes

    @Test func aCodexLoginReplacedOnDiskAfterTheDialogOpenedGetsNoClaim() async throws {
        let claim = CodexResetClaimTests()
        let m = claim.machine
        let engine = await claim.opened()
        let row = try #require(line(m, await engine.snapshot, claim.id)?.rows.first { $0.id == "credit-a" })
        // Another account logs in to the same folder; no discovery runs before "재설정".
        m.makeCodexAccount(".codex", token: "someone-else", accountID: "someone-else-account")

        let after = await engine.press(row, account: claim.id)

        #expect(claim.claims.isEmpty)
        #expect(m.claimEntries.isEmpty)
        #expect(line(m, after, claim.id)?.resultText == Self.notSent)
    }

    @Test func aClaudeLoginOfAnotherOrganizationOnDiskGetsNoClaim() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        // A settled claim of another grant: the organization is known when the dialog opens.
        claim.answer(#"{"result":"not_limited"}"#)
        let known = await engine.claimResetCredit(account: claim.id, credit: "launch-2610-fable")
        try #require(claim.claims.count == 1)
        let row = try #require(line(m, known, claim.id)?.rows.first { $0.id == claim.grant })
        try #require(row.target.owner != nil)
        m.makeClaudeAccount(".claude", token: "replacement")
        m.http.reply(to: Credits.claudeProfile, bearer: "replacement", body: Self.otherProfile)
        m.http.reply(to: Self.otherClaim, body: Credits.json(#"{"result":"reset"}"#))

        let after = await engine.press(row, account: claim.id)

        #expect(claim.claims.count == 1)
        #expect(m.requests(to: Self.otherClaim).isEmpty)
        #expect(line(m, after, claim.id)?.resultText == Self.notSent)
    }

    @Test func aGrantThatEndsWhileItsRequestIDIsWrittenGetsNoNewClaim() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let engine = UsageEngine(environment: m.environment)
        let shown = await engine.refresh()
        let row = try #require(line(m, shown, claim.id)?.rows.first { $0.id == claim.grant })
        let ends = try #require(ClaudeUsage.isoDate("2026-12-16T04:59:00+00:00"))
        let writes = Collected<String>()
        let file = m.claimsFile
        let clock = m.clock
        // The press reads and writes the file first; the second write is the new id.
        m.files.beforeWrite { path in
            guard path == file else { return }
            writes.append(path)
            if writes.values.count == 2 { clock.set(ends.addingTimeInterval(60)) }
        }

        let after = await engine.press(row, account: claim.id)

        #expect(claim.claims.isEmpty)
        #expect(line(m, after, claim.id)?.resultText == "이 크레딧은 더는 쓸 수 없어요")
    }

    @Test(arguments: [false, true])
    func anotherOrganizationIsToldNotSentWhetherOrNotItHasTheGrant(hasTheGrant: Bool) async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        claim.answer(#"{"result":"not_limited"}"#)
        let known = await engine.claimResetCredit(account: claim.id, credit: "launch-2610-fable")
        let row = try #require(line(m, known, claim.id)?.rows.first { $0.id == claim.grant })
        m.makeClaudeAccount(".claude", token: "replacement")
        m.http.reply(to: Credits.claudeProfile, bearer: "replacement", body: Self.otherProfile)
        let grantID = hasTheGrant ? claim.grant : "other_grant"
        m.http.reply(to: Credits.claudeGrants, bearer: "replacement", body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"\#(grantID)","resets_left":1,"usable_now":true}]}}"#))
        m.http.reply(to: Self.otherClaim, body: Credits.json(#"{"result":"reset"}"#))
        // The new login is found and its organization and grants read before "재설정".
        await engine.rediscover(reading: claim.id)
        m.clock.advance(by: 300)
        await engine.refresh()
        try #require(m.requests(to: Credits.claudeGrants).last?.headers["Authorization"] == "Bearer replacement")

        let after = await engine.press(row, account: claim.id)

        #expect(claim.claims.count == 1)
        #expect(m.requests(to: Self.otherClaim).isEmpty)
        #expect(line(m, after, claim.id)?.resultText == Self.notSent)
    }

    // MARK: one claim at a time per owner

    @Test(arguments: [0, 31])
    func aSecondHomeOfTheSameOrganizationTakesNoNewRequestID(daysLater: Int) async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let other = m.path(".claude-other")
        m.makeClaudeAccount(".claude-other", token: "other")
        m.http.reply(to: Credits.claudeGrants, body: Self.lastingGrant)
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        claim.answer(#"{"result":"reset_unconfirmed"}"#)
        await engine.claimResetCredit(account: claim.id, credit: claim.grant)
        let firstID = try #require(Credits.body(claim.claims.first)["request_id"])
        if daysLater > 0 {
            m.clock.advance(by: Double(daysLater) * 86_400)
            await engine.refresh()
        }
        let shown = await engine.snapshot
        let row = try #require(line(m, shown, other)?.rows.first { $0.id == claim.grant })
        claim.answer(#"{"result":"reset"}"#)

        let after = await engine.press(row, account: other)

        #expect(claim.claims.count == 1)
        #expect(Set(m.claimEntries.keys).isSubset(of: [firstID]))
        #expect(line(m, after, other)?.resultText == Self.pending)
    }

    @Test func theAccountsRowsStayOffUntilTheReadsAfterAClaimEnd() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        m.http.reply(to: Credits.claudeGrants, body: Self.lastingGrant)
        let engine = UsageEngine(environment: m.environment)
        let before = await engine.refresh()
        let row = try #require(line(m, before, claim.id)?.rows.first { $0.id == claim.grant })
        let seen = Collected<Snapshot>()
        let watch = Task { for await snapshot in engine.changes { seen.append(snapshot) } }
        defer { watch.cancel() }
        let grants = Credits.claudeGrants
        let http = m.http
        m.http.onSend { request in
            if request.url.absoluteString == grants { http.holdReplies() }
        }
        let first = Task { await engine.press(row, account: claim.id) }
        try await m.waitUntil("the grants are read again") { m.http.heldCount == 1 }
        let worked = { seen.values.last { $0.accounts.first { $0.id == claim.id }?.resetCreditList.outcome == .claimed } }
        try await m.waitUntil("the result is published") { worked() != nil }
        let published = try #require(worked())
        let shown = try #require(line(m, published, claim.id))
        #expect(shown.resultText == "재설정했어요")
        #expect(!shown.rows.isEmpty)
        #expect(shown.rows.allSatisfy { !$0.isUseEnabled })

        // A dialog still up from before sends nothing while the reads are out.
        let second = Task { await engine.press(row, account: claim.id) }
        try await m.waitUntil("the second press waits") { seen.values.last?.accounts.first { $0.id == claim.id }?.resetCreditList.claimingID == claim.grant }
        m.http.onSend { _ in }
        m.http.releaseReplies()
        _ = try await m.finish(first, "the claim ends")
        let after = try await m.finish(second, "the second press ends")

        #expect(claim.claims.count == 1)
        #expect(line(m, after, claim.id)?.resultText == Self.pending)
    }

    // MARK: "재설정했어요" for five seconds

    @Test @MainActor func theClaimedTextLeavesTheAppFiveSecondsLater() async throws {
        let claim = CodexResetClaimTests()
        let m = claim.machine
        let engine = await claim.opened()
        _ = await engine.waitForTokenLedger()
        let seen = Collected<Snapshot>()
        let watch = Task { for await snapshot in engine.changes { seen.append(snapshot) } }
        defer { watch.cancel() }
        let worked = await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        try #require(m.panel(worked).accounts.first?.resetCreditLine?.resultText == "재설정했어요")
        try await m.waitUntil("the claim's snapshots reach the reader") { @Sendable in seen.values.last == worked && m.clock.sleeperCount > 0 }
        let state = AppState()
        state.snapshot = worked
        let redraws = Collected<Int>()
        let model = Collected<String>()
        withObservationTracking { _ = state.snapshot } onChange: { redraws.append(1) }
        let count = seen.values.count

        m.clock.advance(by: PanelResetCredits.claimedShownFor)
        try await m.waitUntil("the expiry is published") { @Sendable in seen.values.count > count }
        let expired = try #require(seen.values.last)
        state.snapshot = expired
        model.append(m.panel(state.snapshot).accounts.first?.resetCreditLine?.resultText ?? "none")

        #expect(redraws.values.count == 1)
        #expect(model.values == ["none"])
    }

    @Test func theClaimedTextGoesFiveSecondsLaterEvenWithTheWallClockSetBack() async throws {
        let claim = CodexResetClaimTests()
        let m = claim.machine
        let engine = await claim.opened()
        _ = await engine.waitForTokenLedger()
        let seen = Collected<Snapshot>()
        let watch = Task { for await snapshot in engine.changes { seen.append(snapshot) } }
        defer { watch.cancel() }
        let worked = await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        try await m.waitUntil("the claim's snapshots reach the reader") { seen.values.last == worked && m.clock.sleeperCount > 0 }
        let count = seen.values.count
        m.clock.set(m.clock.now().addingTimeInterval(-3_600))

        m.clock.advance(by: PanelResetCredits.claimedShownFor)

        try await m.waitUntil("the expiry is published") { seen.values.count > count }
        let last = try #require(seen.values.last)
        #expect(m.panel(last).accounts.first?.resetCreditLine?.resultText == nil)
    }

    @Test func aResultThatCameWithinTheFiveSecondsStays() async throws {
        let claim = CodexResetClaimTests()
        let m = claim.machine
        let engine = await claim.opened()
        _ = await engine.waitForTokenLedger()
        let seen = Collected<Snapshot>()
        let watch = Task { for await snapshot in engine.changes { seen.append(snapshot) } }
        defer { watch.cancel() }
        await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        m.clock.advance(by: 2)
        claim.answer(#"{"code":"nothing_to_reset"}"#)
        let later = await engine.claimResetCredit(account: claim.id, credit: "credit-b")
        try #require(m.panel(later).accounts.first?.resetCreditLine?.resultText == "지금은 재설정할 한도가 없어요")
        try await m.waitUntil("the second claim's snapshots reach the reader") { seen.values.last == later }
        let count = seen.values.count

        // The first claim's five seconds run out: nothing of the later result goes.
        m.clock.advance(by: 3)
        try await Task.sleep(nanoseconds: 200_000_000)

        let now = await engine.snapshot
        #expect(m.panel(now).accounts.first?.resetCreditLine?.resultText == "지금은 재설정할 한도가 없어요")
        let last = try #require(seen.values.last)
        #expect(m.panel(last).accounts.first?.resetCreditLine?.resultText == "지금은 재설정할 한도가 없어요")
    }

    // MARK: a Claude login whose organization is not known yet

    @Test func aRotatedTokenOfAnUnknownOrganizationIsTheSameLogin() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let engine = UsageEngine(environment: m.environment)
        let first = await engine.refresh()
        try #require(line(m, first, claim.id)?.countText != nil)
        try #require(m.requests(to: Credits.claudeProfile).isEmpty)
        m.makeClaudeAccount(".claude", token: "rotated")
        m.clock.advance(by: 300)

        let rotated = await engine.refresh()

        #expect(m.requests(to: Credits.claudeGrants).count == 1)
        #expect(m.requests(to: Credits.claudeProfile).isEmpty)
        #expect(line(m, rotated, claim.id)?.countText == line(m, first, claim.id)?.countText)
    }
}

/// The app's own file, copied as it is (the test target cannot import the app):
/// what decides whether a new snapshot wakes the menu-bar item and the panel.
@Suite struct AppStateCopyTests {
    @Test func theCopyIsTheAppsFile() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let app = tests.appendingPathComponent("../../Sources/AIUsageBar/App/AppState.swift").standardized
        let copy = tests.appendingPathComponent("Support/AppState.swift")
        #expect(try Data(contentsOf: copy) == Data(contentsOf: app))
    }
}
