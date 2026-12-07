import Foundation
import Testing
@testable import UsageCore

/// Claiming a Reset Credit (spec 4.15, AC-40). The two guarantees: a claim
/// whose result is unknown goes out again only under the same request id for
/// the same credit, kept on disk before anything is sent; and a claim goes out
/// only when the user asks, one request per press, never on its own.
@Suite(.timeLimit(.minutes(1))) struct CodexResetClaimTests {
    let machine = FakeMachine()
    var id: String { machine.path(".codex") }

    init() {
        machine.makeCodexAccount(".codex", token: "cx")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 2]])))
        machine.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
        answer(#"{"code":"reset","credit":{"id":"credit-a"},"windows_reset":2}"#)
    }

    func answer(_ body: String, status: Int = 200) {
        machine.http.reply(to: Credits.codexConsume, status: status, body: Credits.json(body))
    }

    /// An engine as the app has one when the user presses "재설정": refreshed,
    /// with the line opened.
    func opened() async -> UsageEngine {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.loadResetCredits(id)
        return engine
    }

    var claims: [HTTPRequest] { machine.requests(to: Credits.codexConsume) }
    var sentIDs: [String] { claims.map { Credits.body($0)["redeem_request_id"] ?? "" } }

    @Test func theRequestIDIsOnDiskBeforeTheOneClaimGoesOut() async throws {
        let engine = await opened()
        let usageBefore = machine.requests(to: Codex.usageURL).count
        let onDiskAtSend = Box<[String]>()
        let file = machine.claimsFile
        machine.http.onSend { request in
            guard request.url.absoluteString == Credits.codexConsume else { return }
            let data = FileManager.default.contents(atPath: file) ?? Data()
            let entries = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            onDiskAtSend.set(Array(entries.keys))
        }

        let snapshot = await engine.claimResetCredit(account: id, credit: "credit-a")

        #expect(claims.count == 1)
        let claim = try #require(claims.first)
        let requestID = try #require(Credits.body(claim)["redeem_request_id"])
        #expect(Credits.isLowercaseUUID(requestID))
        #expect(onDiskAtSend.value == [requestID])
        #expect(Credits.body(claim) == ["redeem_request_id": requestID, "credit_id": "credit-a"])
        #expect(claim.method == "POST")
        #expect(claim.timeout == 25)
        #expect(claim.headers["OpenAI-Beta"] == "codex-1")
        #expect(claim.headers["originator"] == "Codex Desktop")
        #expect(claim.headers["Content-Type"] == "application/json")
        #expect(claim.headers["Authorization"] == "Bearer cx")
        // Worked: the id is dropped, the usage read once more, the row gone.
        #expect(machine.claimEntries.isEmpty)
        #expect(machine.requests(to: Codex.usageURL).count == usageBefore + 1)
        let line = try #require(machine.panel(snapshot).accounts.first?.resetCreditLine)
        #expect(line.resultText == "재설정했어요")
        #expect(line.rows.map(\.id) == ["credit-b"])
        machine.clock.advance(by: 5)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == nil)
    }

    @Test func anUnknownResultIsSentAgainOnlyUnderTheSameIDEvenAfterARestart() async throws {
        answer("", status: 502)
        let engine = await opened()
        let first = await engine.claimResetCredit(account: id, credit: "credit-a")
        #expect(machine.panel(first).accounts.first?.resetCreditLine?.resultText == "결과를 확인하지 못했어요. 다시 누르면 같은 요청으로 확인해요.")
        #expect(machine.claimEntries.count == 1)

        // No refresh sends it again on its own.
        for _ in 1...3 {
            machine.clock.advance(by: 5 * 60)
            await engine.refresh()
        }
        #expect(claims.count == 1)

        await engine.claimResetCredit(account: id, credit: "credit-a")
        let restarted = await opened()
        answer(#"{"code":"already_redeemed"}"#)
        let settled = await restarted.claimResetCredit(account: id, credit: "credit-a")

        #expect(claims.count == 3)
        #expect(Set(sentIDs).count == 1)
        #expect(claims.allSatisfy { Credits.body($0)["credit_id"] == "credit-a" })
        #expect(machine.claimEntries.isEmpty)
        #expect(machine.panel(settled).accounts.first?.resetCreditLine?.resultText == "재설정했어요")
    }

    @Test(arguments: [HTTPError.timedOut, HTTPError.unreachable("offline")])
    func noAnswerKeepsTheID(_ error: HTTPError) async throws {
        machine.http.reply(to: Credits.codexConsume, .error(error))
        let engine = await opened()
        await engine.claimResetCredit(account: id, credit: "credit-a")
        await engine.claimResetCredit(account: id, credit: "credit-a")
        #expect(claims.count == 2)
        #expect(Set(sentIDs).count == 1)
        #expect(machine.claimEntries.keys.sorted() == [sentIDs[0]])
    }

    @Test func noClaimGoesOutWhenItsIDCannotBeWrittenFirst() async throws {
        let engine = await opened()
        machine.setPermissions(0o500, machine.state)
        defer { machine.setPermissions(0o700, machine.state) }

        let snapshot = await engine.claimResetCredit(account: id, credit: "credit-a")

        #expect(claims.isEmpty)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == "재설정하지 못했어요. 다시 시도해 주세요.")
    }

    @Test func noClaimGoesOutWhenTheIDsFileCannotBeRead() async throws {
        let engine = await opened()
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: machine.claimsFile))
        machine.setPermissions(0o000, machine.claimsFile)
        defer { machine.setPermissions(0o600, machine.claimsFile) }

        let snapshot = await engine.claimResetCredit(account: id, credit: "credit-a")

        #expect(claims.isEmpty)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == "재설정하지 못했어요. 다시 시도해 주세요.")
    }

    @Test func refreshesNeverClaim() async {
        let engine = await opened()
        for _ in 1...13 {
            machine.clock.advance(by: 5 * 60)
            await engine.refresh()
            await engine.loadResetCredits(id)
        }
        #expect(claims.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: machine.claimsFile))
    }

    @Test func anIDLeftForThirtyDaysIsDropped() async throws {
        answer("", status: 500)
        let engine = await opened()
        await engine.claimResetCredit(account: id, credit: "credit-a")
        machine.clock.advance(by: 30 * 86_400)
        await engine.claimResetCredit(account: id, credit: "credit-a")
        #expect(Set(sentIDs).count == 1, "30 days to the second")

        // "다시 확인" of an id gone from the file sends nothing and goes; the
        // next "사용" takes a new id.
        machine.clock.advance(by: 1)
        let gone = await engine.claimResetCredit(account: id, credit: "credit-a")
        #expect(claims.count == 2)
        #expect(machine.panel(gone).accounts.first?.resetCreditLine?.recheck == nil)
        await engine.claimResetCredit(account: id, credit: "credit-a")
        #expect(Set(sentIDs).count == 2)
        #expect(machine.claimEntries.keys.sorted() == [sentIDs.last ?? ""])
    }

    @Test func aSecondPressWhileAClaimIsOutSendsNothing() async throws {
        let engine = await opened()
        machine.http.holdReplies()
        let first = Task { await engine.claimResetCredit(account: id, credit: "credit-a") }
        try await machine.waitUntil("the claim is out") { machine.http.heldCount == 1 }
        // Awaited with a deadline: a second press that waits for the first
        // claim instead of returning must fail here rather than hang.
        let second = Task { await engine.claimResetCredit(account: id, credit: "credit-b") }
        let during = try await machine.finish(second, "the second press returns while the first claim is out")
        let line = try #require(machine.panel(during).accounts.first?.resetCreditLine)
        #expect(line.rows.map(\.isUseEnabled) == [false, false])
        #expect(line.rows.first?.useTitle == "재설정 중…")
        machine.http.releaseReplies()
        _ = try await machine.finish(first, "the claim ends")
        #expect(claims.count == 1)
    }

    @Test func whatEachResultDoesWithTheIDAndTheRows() async throws {
        let cases: [(body: String, status: Int, text: String?, kept: Bool)] = [
            (#"{"code":"nothing_to_reset"}"#, 200, "지금은 재설정할 한도가 없어요", false),
            (#"{"code":"no_credit"}"#, 200, "이 크레딧은 더는 쓸 수 없어요", false),
            (#"{"code":"something_new"}"#, 200, "결과를 확인하지 못했어요. 다시 누르면 같은 요청으로 확인해요.", true),
            (#"{"windows_reset":1}"#, 200, "결과를 확인하지 못했어요. 다시 누르면 같은 요청으로 확인해요.", true),
            ("", 429, "결과를 확인하지 못했어요. 다시 누르면 같은 요청으로 확인해요.", true),
            ("", 403, "이 로그인으로는 크레딧을 쓸 수 없어요. 다시 로그인해 주세요.", true),
            ("", 401, nil, true),
        ]
        for item in cases {
            let machine = FakeMachine()
            machine.makeCodexAccount(".codex", token: "cx")
            machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 2]])))
            machine.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
            machine.http.reply(to: Credits.codexConsume, status: item.status, body: Credits.json(item.body))
            let engine = UsageEngine(environment: machine.environment)
            await engine.refresh()
            await engine.loadResetCredits(machine.path(".codex"))

            let snapshot = await engine.claimResetCredit(account: machine.path(".codex"), credit: "credit-a")

            let account = try #require(snapshot.accounts.first)
            #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == item.text, "\(item)")
            #expect(machine.claimEntries.isEmpty == !item.kept, "\(item)")
            #expect(machine.requests(to: Codex.usageURL).count == 1, "no usage read after \(item)")
            #expect(machine.requests(to: Credits.codexList).count == (item.body.contains("no_credit") ? 2 : 1), "\(item)")
            #expect((account.problem == .loginExpired) == (item.status == 401), "\(item)")
        }
    }

    @Test func aHiddenAccountsCreditIsNeverClaimed() async throws {
        let engine = await opened()
        try machine.hide(".codex")
        await engine.settingsChanged()
        await engine.claimResetCredit(account: id, credit: "credit-a")
        #expect(claims.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: machine.claimsFile))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ClaudeResetClaimTests {
    let machine = FakeMachine()
    var id: String { machine.path(".claude") }
    let grant = "free_reset_oct_2026"

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Credits.claudeGrants, body: Fixture.capturedBody("claude-reset-grants.json"))
        machine.http.reply(to: Credits.claudeProfile, body: Credits.profile)
        answer(#"{"result":"reset","resets_left":0,"cleared":["seven_day"]}"#)
        machine.installClaude()
    }

    func answer(_ body: String, status: Int = 200) {
        machine.http.reply(to: Credits.claudeClaim, status: status, body: Credits.json(body))
    }

    var claims: [HTTPRequest] { machine.requests(to: Credits.claudeClaim) }

    @Test func aClaimAsksForTheOrganizationThenClaimsOnceAndReadsAgain() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let before = machine.http.requestCount

        let snapshot = await engine.claimResetCredit(account: id, credit: grant)

        let sent = Array(machine.http.requests.dropFirst(before)).map(\.url.absoluteString)
        #expect(sent == [Credits.claudeProfile, Credits.claudeClaim, Claude.usageURL, Credits.claudeGrants])
        let claim = try #require(claims.first)
        let requestID = try #require(Credits.body(claim)["request_id"])
        #expect(Credits.isLowercaseUUID(requestID))
        #expect(Credits.body(claim) == ["program": "cedar_ember", "grant_id": grant, "request_id": requestID])
        #expect(claim.method == "POST")
        #expect(claim.timeout == 25)
        #expect(claim.headers["User-Agent"] == "claude-cli/2.1.334 (external, cli)")
        #expect(claim.headers["Authorization"] == "Bearer main")
        #expect(machine.requests(to: Credits.claudeProfile).first?.headers["Authorization"] == "Bearer main")
        #expect(machine.claimEntries.isEmpty)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == "재설정했어요")

        // The organization is kept for the run.
        await engine.claimResetCredit(account: id, credit: grant)
        #expect(machine.requests(to: Credits.claudeProfile).count == 1)
        #expect(claims.count == 2)
    }

    @Test func anUnconfirmedClaimIsSentAgainOnlyUnderTheSameIDEvenAfterARestart() async throws {
        answer(#"{"result":"reset_unconfirmed"}"#)
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.claimResetCredit(account: id, credit: grant)
        answer(#"{"result":"stamp_indeterminate"}"#)
        await engine.claimResetCredit(account: id, credit: grant)
        #expect(machine.claimEntries.count == 1)

        let restarted = UsageEngine(environment: machine.environment)
        await restarted.refresh()
        answer(#"{"result":"already_used"}"#)
        await restarted.claimResetCredit(account: id, credit: grant)

        #expect(claims.count == 3)
        #expect(Set(claims.map { Credits.body($0)["request_id"] ?? "" }).count == 1)
        #expect(claims.allSatisfy { Credits.body($0)["grant_id"] == grant })
        #expect(machine.claimEntries.isEmpty)
    }

    @Test func noRequestAtAllWhenTheIDCannotBeWrittenFirst() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let before = machine.http.requestCount
        machine.setPermissions(0o500, machine.state)
        defer { machine.setPermissions(0o700, machine.state) }

        await engine.claimResetCredit(account: id, credit: grant)

        #expect(machine.http.requestCount == before)
    }

    @Test func aMalformedGrantIDIsNeverSent() async throws {
        machine.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"Bad.Grant","resets_left":1,"usable_now":true}]}}"#))
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let before = machine.http.requestCount

        await engine.claimResetCredit(account: id, credit: "Bad.Grant")

        #expect(machine.http.requestCount == before)
        #expect(!FileManager.default.fileExists(atPath: machine.claimsFile))
    }

    @Test func aGrantThatCannotBeUsedNowIsNotSent() async throws {
        machine.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"g","resets_left":1,"usable_now":true,"paused":true}]}}"#))
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let before = machine.http.requestCount

        let snapshot = await engine.claimResetCredit(account: id, credit: "g")

        // Whose login it is comes first; the grant is checked before any id or claim.
        #expect(Array(machine.http.requests.dropFirst(before)).map(\.url.absoluteString) == [Credits.claudeProfile])
        #expect(!FileManager.default.fileExists(atPath: machine.claimsFile) || machine.claimEntries.isEmpty)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == "지금은 쓸 수 없어요. 잠시 뒤 다시 시도해 주세요.")
    }

    /// With no grant read this run (only the restore at launch), the grants
    /// are read after the owner and before the claim, which goes out only
    /// with a reset left.
    @Test func grantsNotReadThisRunAreReadBeforeTheClaim() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.restore()

        await engine.claimResetCredit(account: id, credit: grant)

        #expect(machine.http.requests.map(\.url.absoluteString).prefix(3) == [Credits.claudeProfile, Credits.claudeGrants, Credits.claudeClaim])
    }

    @Test func noGrantLeftInThatReadSendsNothing() async throws {
        machine.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"free_reset_oct_2026","resets_left":0}]}}"#))
        let engine = UsageEngine(environment: machine.environment)
        await engine.restore()

        await engine.claimResetCredit(account: id, credit: grant)

        #expect(machine.http.requests.map(\.url.absoluteString) == [Credits.claudeProfile, Credits.claudeGrants])
    }

    @Test(arguments: [
        ("not_limited", "지금은 재설정할 한도가 없어요", false),
        ("unknown_grant", "이 크레딧은 더는 쓸 수 없어요", false),
        ("not_next_grant", "다른 크레딧을 먼저 써야 해요. 아무것도 쓰지 않았어요.", false),
        ("cooldown", "지금은 쓸 수 없어요. 잠시 뒤 다시 시도해 주세요.", false),
        ("put_already_used", "결과를 확인하지 못했어요. 다시 누르면 같은 요청으로 확인해요.", true),
    ])
    func whatEachResultSays(_ result: String, _ text: String, _ kept: Bool) async throws {
        answer(#"{"result":"\#(result)"}"#)
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let snapshot = await engine.claimResetCredit(account: id, credit: grant)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.resultText == text)
        #expect(machine.claimEntries.isEmpty == !kept)
    }

    @Test func anUnavailableResultSaysWhyInItsReason() {
        func outcome(_ body: String, status: Int = 200) -> ResetClaimOutcome {
            ClaudeResetGrants.outcome(HTTPResponse(status: status, body: Credits.json(body)))
        }
        #expect(outcome(#"{"result":"unavailable","reason":"paused"}"#) == .notNow)
        #expect(outcome(#"{"result":"unavailable","reason":"low_priority_active"}"#) == .notNow)
        #expect(outcome(#"{"result":"unavailable"}"#) == .unknown)
        #expect(outcome(#"{"result":"ineligible"}"#) == .noLongerAvailable)
        #expect(outcome(#"{"result":"no_grant"}"#) == .noLongerAvailable)
        #expect(outcome(#"{"resets_left":0}"#) == .unknown)
        #expect(outcome("", status: 503) == .unknown)
        #expect(outcome("", status: 401) == .loginExpired)
        #expect(outcome("", status: 403) == .forbidden)
    }

    @Test func aRefusedClaimShowsTheExpiredLoginAndKeepsTheID() async throws {
        answer("", status: 401)
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let snapshot = await engine.claimResetCredit(account: id, credit: grant)
        #expect(snapshot.accounts.first?.problem == .loginExpired)
        #expect(machine.panel(snapshot).accounts.first?.warning?.kind == .loginExpired)
        #expect(machine.claimEntries.count == 1)
    }

    @Test func claimingNeverWritesAClaudeCredential() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.claimResetCredit(account: id, credit: grant)
        #expect(machine.writesUnderHome.isEmpty)
    }
}
