import Foundation
import Testing
@testable import UsageCore

/// Which claim goes out and to whom (spec 4.15): only the one the dialog was
/// opened for, to the login owner it named, and a claim with no known result
/// stays with its owner rather than with an Account folder.
@Suite(.timeLimit(.minutes(1))) struct ResetClaimTargetTests {
    static let otherClaim = "https://api.anthropic.com/api/organizations/other-org/reset_rate_limits"
    static let otherProfile = Credits.json(#"{"organization":{"uuid":"other-org"}}"#)

    func line(_ machine: FakeMachine, _ snapshot: Snapshot, _ id: String) -> PanelResetCredits? {
        machine.panel(snapshot).accounts.first { $0.id == id }?.resetCreditLine
    }

    @Test func aRecheckAskedForOneOrganizationSendsNothingOnceItsHomeIsAnother() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        claim.answer(#"{"result":"reset_unconfirmed"}"#)
        let pending = await engine.claimResetCredit(account: claim.id, credit: claim.grant)
        let asked = try #require(line(m, pending, claim.id)?.recheck)
        let firstID = try #require(Credits.body(claim.claims.first)["request_id"])
        m.makeClaudeAccount(".claude", token: "replacement")
        m.http.reply(to: Credits.claudeProfile, bearer: "replacement", body: Self.otherProfile)
        m.http.reply(to: Self.otherClaim, body: Credits.json(#"{"result":"reset"}"#))
        await engine.rediscover(reading: claim.id)

        let after = await engine.press(asked, account: claim.id)

        #expect(m.requests(to: Self.otherClaim).isEmpty)
        #expect(claim.claims.count == 1)
        #expect(m.claimEntries.keys.sorted() == [firstID])
        #expect(line(m, after, claim.id)?.resultText == "재설정하지 못했어요. 다시 시도해 주세요.")
    }

    @Test func aRecheckSettledFromAnotherHomeIsWithdrawnAndSendsNothing() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let other = m.path(".claude-other")
        m.makeClaudeAccount(".claude-other", token: "main")
        m.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"free_reset_oct_2026","resets_left":3,"usable_now":true}]}}"#))
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        claim.answer(#"{"result":"reset_unconfirmed"}"#)
        let pending = await engine.claimResetCredit(account: claim.id, credit: claim.grant)
        let asked = try #require(line(m, pending, claim.id)?.recheck)
        // The other home learns its organization: a "사용" of that owner sends nothing now.
        await engine.claimResetCredit(account: other, credit: "launch-2610-fable")
        try #require(claim.claims.count == 1)
        claim.answer(#"{"result":"already_used"}"#)
        let settled = await engine.claimResetCredit(account: other, credit: claim.grant)
        let ids = { Set(claim.claims.compactMap { Credits.body($0)["request_id"] }) }
        try #require(claim.claims.count == 2)
        try #require(ids().count == 1)
        let first = try #require(line(m, settled, claim.id))
        #expect(first.recheck == nil)
        #expect(first.resultText == "재설정했어요")

        // A dialog already up for it sends nothing either.
        let after = await engine.press(asked, account: claim.id)

        #expect(claim.claims.count == 2)
        #expect(ids().count == 1)
        #expect(m.claimEntries.isEmpty)
        #expect(line(m, after, claim.id)?.recheck == nil)
    }

    @Test func anOldEntryWithNoOwnerIsNeitherUsedNorDroppedByAnyOwner() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let old = "00000001-1111-4111-8111-111111111111"
        let made = ISO8601DateFormatter().string(from: m.clock.now())
        try FileManager.default.createDirectory(atPath: m.state, withIntermediateDirectories: true)
        m.writeJSON([old: ["home": claim.id, "service": "claude", "credit": claim.grant, "requestId": old, "createdAt": made]], to: m.claimsFile)
        claim.answer(#"{"result":"not_limited"}"#)
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()

        await engine.claimResetCredit(account: claim.id, credit: claim.grant)

        let sent = try #require(Credits.body(claim.claims.first)["request_id"])
        #expect(sent != old)
        #expect(m.claimEntries.keys.sorted() == [old])
    }

    @Test func aTokenRotatedInTheSameOrganizationKeepsTheRecheckAndTheHourlyRead() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        claim.answer(#"{"result":"reset_unconfirmed"}"#)
        let before = await engine.claimResetCredit(account: claim.id, credit: claim.grant)
        try #require(line(m, before, claim.id)?.recheck?.id == claim.grant)
        m.makeClaudeAccount(".claude", token: "rotated")
        m.clock.advance(by: 300)

        let rotated = await engine.refresh()

        let shown = try #require(line(m, rotated, claim.id))
        let recheck = try #require(shown.recheck)
        #expect(recheck.id == claim.grant)
        #expect(recheck.isUseEnabled)
        #expect(!shown.rows.isEmpty)
        #expect(shown.rows.allSatisfy { !$0.isUseEnabled })
        #expect(m.requests(to: Credits.claudeGrants).count == 1)
        await engine.claimResetCredit(account: claim.id, credit: "launch-2610-fable")
        #expect(claim.claims.count == 1)

        // Checked again under the first id, on the new token.
        claim.answer(#"{"result":"already_used"}"#)
        await engine.press(recheck, account: claim.id)
        #expect(claim.claims.count == 2)
        #expect(Set(claim.claims.compactMap { Credits.body($0)["request_id"] }).count == 1)
        #expect(claim.claims.last?.headers["Authorization"] == "Bearer rotated")
    }

    /// Control: what a login of another organization shows.
    @Test func aLoginOfAnotherOrganizationShowsNothingOfTheOldClaim() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        claim.answer(#"{"result":"reset_unconfirmed"}"#)
        await engine.claimResetCredit(account: claim.id, credit: claim.grant)
        m.makeClaudeAccount(".claude", token: "replacement")
        m.http.reply(to: Credits.claudeProfile, bearer: "replacement", body: Self.otherProfile)
        m.http.reply(to: Credits.claudeGrants, bearer: "replacement", body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"other_grant","resets_left":1,"usable_now":true}]}}"#))
        m.clock.advance(by: 300)

        let after = await engine.refresh()

        let shown = try #require(line(m, after, claim.id))
        #expect(shown.recheck == nil)
        #expect(shown.rows.map(\.id) == ["other_grant"])
        #expect(shown.rows.first?.isUseEnabled == true)
    }

    @Test func aCodexLoginUnreadableForAWhileGetsItsRecheckBack() async throws {
        let claim = CodexResetClaimTests()
        let m = claim.machine
        claim.answer("", status: 502)
        let engine = await claim.opened()
        let first = await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        try #require(line(m, first, claim.id)?.recheck?.id == "credit-a")
        let file = claim.id + "/auth.json"
        m.setPermissions(0o000, file)
        defer { m.setPermissions(0o600, file) }
        let missing = await engine.rediscover()
        try #require(missing.accounts.isEmpty)
        m.setPermissions(0o600, file)
        await engine.rediscover(reading: claim.id)

        let back = await engine.loadResetCredits(claim.id)

        let shown = try #require(line(m, back, claim.id))
        #expect(shown.recheck?.id == "credit-a")
        #expect(shown.rows.allSatisfy { !$0.isUseEnabled })
        await engine.claimResetCredit(account: claim.id, credit: "credit-b")
        #expect(claim.claims.count == 1)
    }
}

/// When a claim's result reaches the panel, and what the line counts and lists.
@Suite(.timeLimit(.minutes(1))) struct ResetClaimShownTests {
    @Test func aWorkedClaimIsPublishedAtOnceAndDrawnAgainFiveSecondsLater() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        m.makeCodexAccount(".codex", token: "sleeper")
        try m.hide(".codex")
        m.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer()))
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        m.http.reply(to: Credits.claudeGrants, status: 429, body: Data())
        let seen = Collected<Snapshot>()
        let watcher = Task { for await snapshot in engine.changes { seen.append(snapshot) } }
        defer { watcher.cancel() }
        m.http.holdReplies()
        defer { m.http.releaseReplies() }
        let task = Task { await engine.claimResetCredit(account: claim.id, credit: claim.grant) }
        try await m.waitUntil("the profile is out") { m.http.heldCount == 1 }
        try SettingsStore(environment: m.environment).update { $0.setShown(true, for: m.path(".codex")) }
        await engine.settingsChanged()
        // The reads after the claim are held: the grants it reads again, then
        // the Account shown again meanwhile.
        let held: Set<String> = [Credits.claudeGrants, Codex.usageURL]
        let http = m.http
        m.http.onSend { request in
            if held.contains(request.url.absoluteString) { http.holdReplies() }
        }
        m.http.releaseReplies()
        try await m.waitUntil("the grants are read again") { m.http.heldCount == 1 }
        let worked = { seen.values.filter { $0.accounts.first { $0.id == claim.id }?.resetCreditList.outcome == .claimed } }

        try await m.waitUntil("the result is published") { !worked().isEmpty }
        let first = try #require(worked().first)
        #expect(m.panel(first).accounts.first { $0.id == claim.id }?.resetCreditLine?.resultText == "재설정했어요")
        let published = seen.values.count
        m.clock.advance(by: 5)
        try await m.waitUntil("the line is drawn again") { seen.values.count > published }
        let redrawn = try #require(seen.values.last)
        #expect(redrawn != seen.values[published - 1])
        #expect(m.panel(redrawn).accounts.first { $0.id == claim.id }?.resetCreditLine?.resultText == nil)

        m.http.releaseReplies()
        try await m.waitUntil("the other Account's read is out") { m.http.heldCount == 1 }
        m.http.releaseReplies()
        _ = try await m.finish(task, "the claim ends")
        #expect(m.requests(to: Codex.usageURL).count == 1)
    }

    @Test func aGrantEndingWhileTheProfileIsReadIsNotClaimed() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        let end = ISO8601DateFormatter().string(from: m.clock.now().addingTimeInterval(2))
        m.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"g","resets_left":2,"ends_at":"\#(end)","usable_now":true}]}}"#))
        let engine = UsageEngine(environment: m.environment)
        let before = await engine.refresh()
        try #require(m.panel(before).accounts.first?.resetCreditLine?.rows.first?.isUseEnabled == true)
        let clock = m.clock
        m.http.onSend { request in
            if request.url.absoluteString == Credits.claudeProfile { clock.advance(by: 3) }
        }

        await engine.claimResetCredit(account: claim.id, credit: "g")

        #expect(claim.claims.isEmpty)
    }

    @Test func anotherCodexOwnerNeverShowsTheOldOwnersCount() async throws {
        let claim = CodexResetClaimTests()
        let m = claim.machine
        let engine = await claim.opened()
        try #require(m.panel(await engine.snapshot).accounts.first?.resetCredits == "2개 남음")
        m.makeCodexAccount(".codex", token: "other", accountID: "other-owner")
        m.http.reply(to: Codex.usageURL, bearer: "other", status: 503, body: Data())

        let failed = await engine.rediscover(reading: claim.id)

        try #require(m.requests(to: Codex.usageURL).last?.headers["Authorization"] == "Bearer other")
        #expect(m.panel(failed).accounts.first?.resetCredits == nil)
        m.http.reply(to: Codex.usageURL, bearer: "other", body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 5]])))
        let read = await engine.refresh()
        #expect(m.panel(read).accounts.first?.resetCredits == "5개 남음")
    }

    @Test func aCodexCreditTheServerListsIsShownWhateverTheLocalClock() async throws {
        let claim = CodexResetClaimTests()
        let m = claim.machine
        let expiry = ISO8601DateFormatter().string(from: m.clock.now().addingTimeInterval(-60))
        m.http.reply(to: Credits.codexList, body: Credits.json(#"{"credits":[{"id":"credit-a","status":"available","expires_at":"\#(expiry)"}]}"#))

        let engine = await claim.opened()

        let snapshot = await engine.snapshot
        try #require(snapshot.accounts.first?.resetCreditList.items?.map(\.id) == ["credit-a"])
        let shown = try #require(m.panel(snapshot).accounts.first?.resetCreditLine)
        #expect(shown.rows.map(\.id) == ["credit-a"])
        #expect(shown.rows.first?.isUseEnabled == true)
    }

    @Test(arguments: [401, 403])
    func aProfileThatCannotBeReadSendsNothingAndSaysSo(_ status: Int) async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        m.http.reply(to: Credits.claudeProfile, status: status, body: Data())
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()

        let after = await engine.claimResetCredit(account: claim.id, credit: claim.grant)

        #expect(claim.claims.isEmpty)
        #expect(m.panel(after).accounts.first?.resetCreditLine?.resultText == "재설정하지 못했어요. 다시 시도해 주세요.")
        #expect(after.accounts.first?.problem == nil)
    }

    /// Control: a claim itself refused keeps its own warning.
    @Test func aRefusedClaimKeepsItsWarning() async throws {
        let claim = ClaudeResetClaimTests()
        let m = claim.machine
        claim.answer("", status: 403)
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()

        let after = await engine.claimResetCredit(account: claim.id, credit: claim.grant)

        #expect(claim.claims.count == 1)
        #expect(m.panel(after).accounts.first?.resetCreditLine?.resultText == "이 로그인으로는 크레딧을 쓸 수 없어요. 다시 로그인해 주세요.")
    }
}

/// Values handed over from another task, in order.
final class Collected<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [T] = []
    var values: [T] { lock.withLock { stored } }
    func append(_ value: T) { lock.withLock { stored.append(value) } }
}
