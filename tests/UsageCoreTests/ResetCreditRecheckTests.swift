import Foundation
import Testing
@testable import UsageCore

/// "다시 확인" on a Reset Credit line (spec 4.15): what the panel offers for a
/// claim with no known result, whatever the list and the count say meanwhile.
@Suite(.timeLimit(.minutes(1))) struct ResetCreditRecheckTests {
    @Test func anUnconfirmedClaimOffersDaSiHwaginUntilItsResultIsKnown() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        claim.answer("", status: 502)
        let engine = await claim.opened()
        let original = try #require(machine.panel(await engine.snapshot).accounts.first?.resetCreditLine?.rows.first { $0.id == "credit-a" })
        await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 0]])))
        let refreshed = await engine.refresh()

        let line = try #require(machine.panel(refreshed).accounts.first?.resetCreditLine)
        #expect(line.countText == "0개 남음")
        #expect(!line.canExpand)
        let recheck = try #require(line.recheck)
        #expect(recheck.id == "credit-a")
        #expect(recheck.useTitle == "다시 확인")
        #expect(recheck.useAccessibilityName == "다시 확인")
        #expect(recheck.isUseEnabled)
        #expect(recheck.confirmTitle == original.confirmTitle)
        #expect(recheck.confirmMessage == original.confirmMessage)

        claim.answer(#"{"code":"already_redeemed"}"#)
        let settled = await engine.claimResetCredit(account: claim.id, credit: recheck.id)
        let after = try #require(machine.panel(settled).accounts.first?.resetCreditLine)
        #expect(after.recheck == nil)
        #expect(after.resultText == "재설정했어요")
    }

    @Test func daSiHwaginIsOffWhileItsClaimIsOut() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        claim.answer("", status: 502)
        let engine = await claim.opened()
        await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        machine.http.holdReplies()
        defer { machine.http.releaseReplies() }
        let again = Task { await engine.claimResetCredit(account: claim.id, credit: "credit-a") }
        try await machine.waitUntil("the second claim is out") { machine.http.heldCount == 1 }

        let line = try #require(machine.panel(await engine.snapshot).accounts.first?.resetCreditLine)
        #expect(line.recheck?.isUseEnabled == false)
        #expect(line.recheck?.useTitle == "재설정 중…")

        machine.http.releaseReplies()
        _ = try await machine.finish(again, "the second claim ends")
    }

    /// A Claude claim that worked while its grants could not be read after:
    /// the line holds the result alone, with no count.
    @Test func aWorkedClaimWithNoCountShowsNoCount() async throws {
        let claim = ClaudeResetClaimTests()
        let machine = claim.machine
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.http.reply(to: Credits.claudeGrants, status: 503, body: Data())

        let snapshot = await engine.claimResetCredit(account: claim.id, credit: claim.grant)

        let line = try #require(machine.panel(snapshot).accounts.first?.resetCreditLine)
        #expect(line.countText == nil)
        #expect(!line.canExpand)
        #expect(line.resultText == "재설정했어요")
        #expect(line.accessibilityLabel == "한도 재설정")
    }
}
