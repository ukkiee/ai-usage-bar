import Foundation
import Testing
@testable import UsageCore

/// The guards around a Reset Credit claim (spec 4.15): which login a request id
/// belongs to, the claims file read and written before any request of a press,
/// a claim with no known result checked again under its own id, and the rows and
/// counts the panel offers meanwhile.
@Suite(.timeLimit(.minutes(1))) struct ResetCreditOwnerTests {
    @Test func oneOwnerInTwoHomesSendsOneRequestID() async throws {
        let machine = FakeMachine()
        machine.makeCodexAccount(".codex", token: "cx", accountID: "shared-owner")
        machine.makeCodexAccount(".codex-work", token: "work", accountID: "shared-owner")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 2]])))
        machine.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
        machine.http.reply(to: Credits.codexConsume, status: 502, body: Data())
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        for folder in [".codex", ".codex-work"] { await engine.loadResetCredits(machine.path(folder)) }

        await engine.claimResetCredit(account: machine.path(".codex"), credit: "credit-a")
        await engine.claimResetCredit(account: machine.path(".codex-work"), credit: "credit-a")

        let claims = machine.requests(to: Credits.codexConsume)
        #expect(claims.count == 2)
        #expect(Set(claims.map { Credits.body($0)["redeem_request_id"] ?? "" }).count == 1)
        #expect(machine.claimEntries.count == 1)
    }

    @Test func anotherOrganizationNeitherUsesNorDropsThisOrganizationsID() async throws {
        let machine = FakeMachine()
        let id = machine.path(".claude")
        let grant = "free_reset_oct_2026"
        let secondURL = "https://api.anthropic.com/api/organizations/second-org/reset_rate_limits"
        machine.installClaude()
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Credits.claudeGrants, body: Fixture.capturedBody("claude-reset-grants.json"))
        machine.http.reply(to: Credits.claudeProfile, body: Credits.profile)
        machine.http.reply(to: Credits.claudeProfile, bearer: "second", body: Credits.json(#"{"organization":{"uuid":"second-org"}}"#))
        machine.http.reply(to: Credits.claudeClaim, body: Credits.json(#"{"result":"reset_unconfirmed"}"#))
        machine.http.reply(to: secondURL, body: Credits.json(#"{"result":"unknown_grant"}"#))

        for token in ["main", "second", "main"] {
            machine.makeClaudeAccount(".claude", token: token)
            let engine = UsageEngine(environment: machine.environment)
            await engine.refresh()
            await engine.claimResetCredit(account: id, credit: grant)
        }

        let first = machine.requests(to: Credits.claudeClaim)
        let second = machine.requests(to: secondURL)
        #expect(first.count == 2)
        #expect(second.count == 1)
        #expect(Set(first.map { Credits.body($0)["request_id"] ?? "" }).count == 1)
        #expect(Credits.body(second.first)["request_id"] != Credits.body(first.first)["request_id"])
        #expect(machine.claimEntries.keys.sorted() == [Credits.body(first.first)["request_id"] ?? ""])
    }

    @Test func aNewLoginInTheSameHomeDropsTheOldOrganizationAndRows() async throws {
        let machine = FakeMachine()
        let id = machine.path(".claude")
        let grant = "free_reset_oct_2026"
        let secondURL = "https://api.anthropic.com/api/organizations/second-org/reset_rate_limits"
        machine.installClaude()
        machine.makeClaudeAccount(".claude", token: "main")
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Credits.claudeGrants, body: Fixture.capturedBody("claude-reset-grants.json"))
        machine.http.reply(to: Credits.claudeProfile, body: Credits.profile)
        machine.http.reply(to: Credits.claudeProfile, bearer: "second", body: Credits.json(#"{"organization":{"uuid":"second-org"}}"#))
        machine.http.reply(to: Credits.claudeClaim, body: Credits.json(#"{"result":"reset"}"#))
        machine.http.reply(to: secondURL, body: Credits.json(#"{"result":"reset"}"#))
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.claimResetCredit(account: id, credit: grant)
        #expect(machine.requests(to: Credits.claudeClaim).count == 1)

        machine.makeClaudeAccount(".claude", token: "second")
        let swapped = await engine.rediscover(reading: id)
        #expect((machine.panel(swapped).accounts.first?.resetCreditLine?.rows ?? []).isEmpty, "no row of the old login")

        await engine.claimResetCredit(account: id, credit: grant)

        #expect(machine.requests(to: Credits.claudeClaim).count == 1, "nothing more to the old organization")
        #expect(machine.requests(to: secondURL).count == 1)
        #expect(machine.requests(to: secondURL).first?.headers["Authorization"] == "Bearer second")
    }

    @Test func aCodexLoginWithNoAccountIDSendsNothing() async throws {
        let machine = FakeMachine()
        let id = machine.path(".codex")
        machine.makeFolder(".codex")
        machine.writeJSON(Codex.auth(token: "cx", refreshToken: "cx-refresh", accountID: nil), to: id + "/auth.json")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 2]])))
        machine.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
        machine.http.reply(to: Credits.codexConsume, body: Credits.json(#"{"code":"reset"}"#))
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.loadResetCredits(id)

        let snapshot = await engine.claimResetCredit(account: id, credit: "credit-a")

        #expect(machine.requests(to: Credits.codexConsume).isEmpty)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == "재설정하지 못했어요. 다시 시도해 주세요.")
    }

    /// A file written before request ids were keyed by login names the home
    /// only: no owner takes its id over, and it stays until it is 30 days old.
    @Test func anOldEntryKeyedByHomeIsNeverTakenOver() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        let old = "0f0e0d0c-0000-4000-8000-000000000001"
        let made = ISO8601DateFormatter().string(from: machine.clock.now().addingTimeInterval(-86_400))
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data((#"{"\#(old)":{"home":"\#(claim.id)","service":"codex","credit":"credit-a","requestId":"\#(old)","createdAt":"\#(made)"}}"# + "\n").utf8)
            .write(to: URL(fileURLWithPath: machine.claimsFile))
        claim.answer("", status: 502)
        let engine = await claim.opened()

        await engine.claimResetCredit(account: claim.id, credit: "credit-a")

        #expect(claim.sentIDs.count == 1)
        #expect(claim.sentIDs.first != old)
        #expect(Set(machine.claimEntries.keys) == Set([old] + claim.sentIDs))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ResetClaimsFileFirstTests {
    @Test func anIDAlreadyOnDiskIsNotSentWhenTheFileCannotBeWritten() async throws {
        let claim = CodexResetClaimTests()
        claim.answer("", status: 502)
        let engine = await claim.opened()
        await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        let before = claim.machine.http.requestCount
        claim.machine.setPermissions(0o500, claim.machine.state)
        defer { claim.machine.setPermissions(0o700, claim.machine.state) }

        let snapshot = await engine.claimResetCredit(account: claim.id, credit: "credit-a")

        #expect(claim.machine.http.requestCount == before)
        #expect(claim.machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == "재설정하지 못했어요. 다시 시도해 주세요.")
    }

    /// An id still kept for credit-a, a neighbour due to go, and a file that
    /// cannot be written: dropping the neighbour fails, so nothing is sent.
    @Test func aFailedTidyOfOldIDsSendsNothing() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        claim.answer("", status: 500)
        // Each press in a run of its own, as after restarts.
        await (await claim.opened()).claimResetCredit(account: claim.id, credit: "credit-b")
        machine.clock.advance(by: 86_400)
        await (await claim.opened()).claimResetCredit(account: claim.id, credit: "credit-a")
        try #require(machine.claimEntries.count == 2)
        machine.clock.advance(by: 29 * 86_400 + 2)
        let engine = await claim.opened()
        let before = machine.http.requestCount
        machine.setPermissions(0o500, machine.state)
        defer { machine.setPermissions(0o700, machine.state) }

        await engine.claimResetCredit(account: claim.id, credit: "credit-a")

        #expect(machine.http.requestCount == before)
    }

    @Test func aClaudeAccountOnlyRestoredAsksForNothingWhenTheFileCannotBeWritten() async throws {
        let claim = ClaudeResetClaimTests()
        let machine = claim.machine
        let engine = UsageEngine(environment: machine.environment)
        await engine.restore()
        let before = machine.http.requestCount
        machine.setPermissions(0o500, machine.state)
        defer { machine.setPermissions(0o700, machine.state) }

        await engine.claimResetCredit(account: claim.id, credit: claim.grant)

        #expect(machine.http.requestCount == before)
        #expect(machine.requests(to: Credits.claudeGrants).isEmpty)
    }

    @Test func anIDOlderThanThirtyDaysIsDroppedAtLaunch() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        let old = "0f0e0d0c-0000-4000-8000-000000000002"
        let kept = "0f0e0d0c-0000-4000-8000-000000000003"
        let stamp = { (age: Double) in ISO8601DateFormatter().string(from: machine.clock.now().addingTimeInterval(-age)) }
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        let lines = [
            #"{"\#(old)":{"home":"\#(claim.id)","service":"codex","credit":"credit-a","requestId":"\#(old)","createdAt":"\#(stamp(31 * 86_400))"}"#,
            #","\#(kept)":{"home":"\#(claim.id)","service":"codex","credit":"credit-b","requestId":"\#(kept)","createdAt":"\#(stamp(86_400))"}}"#,
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: machine.claimsFile))

        await UsageEngine(environment: machine.environment).restore()

        #expect(machine.claimEntries.keys.sorted() == [kept])
        #expect(machine.requests(to: Credits.codexConsume).isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1))) struct UnconfirmedClaimTests {
    static let unknownText = "결과를 확인하지 못했어요. 다시 누르면 같은 요청으로 확인해요."

    @Test func aClaimWithNoKnownResultIsCheckedAgainWithNoCreditLeft() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        claim.answer("", status: 502)
        let engine = await claim.opened()
        await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 0]])))
        let refreshed = await engine.refresh()
        let line = try #require(machine.panel(refreshed).accounts.first?.resetCreditLine)
        #expect(line.resultText == Self.unknownText)
        #expect(line.rows.allSatisfy { !$0.isUseEnabled })

        await engine.claimResetCredit(account: claim.id, credit: "credit-b")
        #expect(claim.claims.count == 1, "no other credit while the first is unconfirmed")

        claim.answer(#"{"code":"already_redeemed"}"#)
        await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        #expect(claim.claims.count == 2)
        #expect(Set(claim.sentIDs).count == 1)
        #expect(claim.claims.allSatisfy { Credits.body($0)["credit_id"] == "credit-a" })
    }

    @Test func aClaimWithNoKnownResultIsCheckedAgainAfterItsRowLeftTheList() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        claim.answer("", status: 500)
        let engine = await claim.opened()
        await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        machine.clock.advance(by: 16 * 60)
        machine.http.reply(to: Credits.codexList, body: Credits.json(#"{"credits":[{"id":"credit-b","status":"available"}]}"#))
        let reloaded = await engine.loadResetCredits(claim.id)
        let line = try #require(machine.panel(reloaded).accounts.first?.resetCreditLine)
        #expect(line.rows.map(\.id) == ["credit-b"])
        #expect(line.rows.map(\.isUseEnabled) == [false])
        #expect(line.rows.map(\.useAccessibilityName) == ["확인 중인 재설정이 있어요"])

        await engine.claimResetCredit(account: claim.id, credit: "credit-b")
        #expect(claim.claims.count == 1)

        claim.answer(#"{"code":"reset"}"#)
        await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        #expect(claim.claims.count == 2)
        #expect(Set(claim.sentIDs).count == 1)
        #expect(Credits.body(claim.claims.last)["credit_id"] == "credit-a")
        #expect(machine.claimEntries.isEmpty)
    }

    @Test func aClaimThatWorkedSaysSoWhenTheCountCannotBeReadAfter() async throws {
        let claim = ClaudeResetClaimTests()
        let machine = claim.machine
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.http.reply(to: Credits.claudeGrants, status: 429, body: Data())

        let snapshot = await engine.claimResetCredit(account: claim.id, credit: claim.grant)

        let account = try #require(machine.panel(snapshot).accounts.first)
        #expect(account.resetCreditLine?.resultText == "재설정했어요")
        #expect(account.resetCredits != "0개 남음")
        machine.clock.advance(by: 5)
        let later = try #require(machine.panel(snapshot).accounts.first)
        #expect(later.resetCreditLine == nil)
        #expect(later.resetCredits == nil)
    }

    @Test func anAccountShownAgainDuringAClaimIsReadAsTheClaimEnds() async throws {
        let machine = FakeMachine()
        machine.makeCodexAccount(".codex", token: "cx")
        machine.makeCodexAccount(".codex-work", token: "work")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 2]])))
        machine.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
        machine.http.reply(to: Credits.codexConsume, body: Credits.json(#"{"code":"nothing_to_reset"}"#))
        try machine.hide(".codex-work")
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.loadResetCredits(machine.path(".codex"))
        let workReads = { machine.requests(to: Codex.usageURL).filter { $0.headers["Authorization"] == "Bearer work" }.count }
        #expect(workReads() == 0)

        machine.http.holdReplies()
        let claim = Task { await engine.claimResetCredit(account: machine.path(".codex"), credit: "credit-a") }
        try await machine.waitUntil("the claim is out") { machine.http.heldCount == 1 }
        try SettingsStore(environment: machine.environment).update { $0.setShown(true, for: machine.path(".codex-work")) }
        await engine.settingsChanged()
        machine.http.releaseReplies()
        _ = try await machine.finish(claim, "the claim ends")

        #expect(workReads() == 1)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ResetCreditReadTimingTests {
    @Test func anOlderListReadNeverReplacesANewerOne() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        let engine = await claim.opened()
        machine.clock.advance(by: 16 * 60)
        machine.http.reply(to: Credits.codexList, .stall(machine.clock))
        let older = Task { await engine.loadResetCredits(claim.id) }
        try await machine.waitUntil("the older list read is out") { machine.clock.sleeperCount == 1 }
        machine.http.reply(to: Credits.codexList, body: Credits.json(#"{"credits":[{"id":"credit-b","status":"available"}]}"#))
        claim.answer(#"{"code":"no_credit"}"#)
        let newer = await engine.claimResetCredit(account: claim.id, credit: "credit-a")
        #expect(newer.accounts.first?.resetCreditList.items?.map(\.id) == ["credit-b"])

        machine.clock.wakeEveryone()
        let last = try await machine.finish(older, "the older read times out")
        #expect(last.accounts.first?.resetCreditList.items?.map(\.id) == ["credit-b"])
        let before = machine.requests(to: Credits.codexList).count
        await engine.loadResetCredits(claim.id)
        #expect(machine.requests(to: Credits.codexList).count == before)
    }

    @Test func aGrantPastItsEndLeavesTheCountAndCannotBeClaimed() async throws {
        let claim = ClaudeResetClaimTests()
        let machine = claim.machine
        let end = ISO8601DateFormatter().string(from: machine.clock.now().addingTimeInterval(30))
        machine.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"g","resets_left":2,"ends_at":"\#(end)","usable_now":true}]}}"#))
        let engine = UsageEngine(environment: machine.environment)
        let first = await engine.refresh()
        #expect(machine.panel(first).accounts.first?.resetCredits == "2개 남음")
        machine.clock.advance(by: 300)

        let later = await engine.refresh()

        let account = try #require(machine.panel(later).accounts.first)
        #expect(account.resetCredits == "0개 남음")
        #expect(account.resetCreditLine?.rows.isEmpty == true)
        await engine.claimResetCredit(account: claim.id, credit: "g")
        #expect(claim.claims.isEmpty)
        #expect(machine.requests(to: Credits.claudeGrants).count == 1)
    }

    @Test(.holdsAThread) func aGrantReadHiddenBeforeItWentOutIsDueOnceShownAgain() async throws {
        let claim = ClaudeResetClaimTests()
        let machine = claim.machine
        let started = Box<Bool>()
        let go = DispatchSemaphore(value: 0)
        machine.processes.handler = { _ in
            started.set(true)
            HoldsAThread.check()
            _ = go.wait(timeout: .now() + 5)
            return ProcessResult(exitCode: 0, stdout: Data("2.1.334 (Claude Code)\n".utf8))
        }
        let engine = UsageEngine(environment: machine.environment)
        let first = Task { await engine.refresh() }
        defer { go.signal() }
        try await machine.waitUntil("the version is being read") { started.value == true }
        try machine.hide(".claude")
        await engine.settingsChanged()
        go.signal()
        _ = try await machine.finish(first, "the first refresh ends")
        #expect(machine.requests(to: Credits.claudeGrants).isEmpty)

        try SettingsStore(environment: machine.environment).update { $0.setShown(true, for: claim.id) }
        await engine.settingsChanged()
        machine.clock.advance(by: 300)
        await engine.refresh()

        #expect(machine.requests(to: Credits.claudeGrants).count == 1)
    }

    @Test func aVersionThatCannotBeReadIsNotAskedForAgain() async throws {
        let claim = ClaudeResetClaimTests()
        let machine = claim.machine
        machine.installClaude(version: "unknown")
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.clock.advance(by: 3_601)
        await engine.refresh()

        #expect(machine.versionRuns == 1)
        #expect(machine.requests(to: Credits.claudeGrants).isEmpty)
    }

    @Test func noRowCanBeUsedWhileTheListIsReadAgain() async throws {
        let claim = CodexResetClaimTests()
        let machine = claim.machine
        let engine = await claim.opened()
        machine.clock.advance(by: 16 * 60)
        machine.http.holdReplies()
        let reading = Task { await engine.loadResetCredits(claim.id) }
        defer { machine.http.releaseReplies() }
        try await machine.waitUntil("the list read is out") { machine.http.heldCount == 1 }

        let line = try #require(machine.panel(await engine.snapshot).accounts.first?.resetCreditLine)
        #expect(line.statusText == "불러오는 중…")
        #expect(line.rows.filter(\.isUseEnabled).isEmpty)

        machine.http.releaseReplies()
        _ = try await machine.finish(reading, "the list read ends")
    }
}
