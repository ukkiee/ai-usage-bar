import Foundation
import Testing
@testable import UsageCore

/// Reading Reset Credits (spec 4.15, AC-15, AC-39): Codex's count from its
/// usage answer and its list only when the line is opened; Claude's grants at
/// most once an hour, with Claude Code's User-Agent. Answers are client
/// fixture shapes, not measured ones.
@Suite(.timeLimit(.minutes(1))) struct CodexResetCreditReadTests {
    let machine = FakeMachine()
    var id: String { machine.path(".codex") }

    init() {
        machine.makeCodexAccount(".codex", token: "cx")
        usage(credits: 2)
        machine.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
    }

    func usage(credits: Any?) {
        let extra: [String: Any] = credits.map { ["rate_limit_reset_credits": ["available_count": $0]] } ?? [:]
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: extra)))
    }

    @Test func theCountComesFromUsageAndTheListIsAskedForOnlyWhenOpened() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let refreshed = await engine.refresh()
        #expect(machine.requests(to: Credits.codexList).isEmpty)
        let line = try #require(machine.panel(refreshed).accounts.first?.resetCreditLine)
        #expect(line.countText == "2개 남음")
        #expect(line.canExpand)
        #expect(line.accessibilityLabel == "한도 재설정 2회 사용 가능")

        let opened = await engine.loadResetCredits(id)

        let list = machine.requests(to: Credits.codexList)
        #expect(list.count == 1)
        #expect(list.first?.method == "GET")
        #expect(list.first?.headers == [
            "Authorization": "Bearer cx", "ChatGPT-Account-Id": ".codex-account",
            "Accept": "application/json", "OpenAI-Beta": "codex-1", "originator": "Codex Desktop",
        ])
        let rows = try #require(machine.panel(opened).accounts.first?.resetCreditLine).rows
        #expect(rows.map(\.id) == ["credit-a", "credit-b"])
        #expect(rows.map(\.text) == ["전체 재설정 · 12월 12일 07:00까지", "전체 재설정 · 만료 없음"])
        #expect(rows.allSatisfy { $0.isUseEnabled && $0.useTitle == "사용" })
        #expect(rows.first?.confirmTitle == "codex의 한도를 지금 재설정할까요?")
        #expect(rows.first?.confirmMessage == "5시간·주간 한도를 지금 채워요. 되돌릴 수 없어요.")
    }

    @Test func aListReadWithinFifteenMinutesIsUsedAgain() async {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.loadResetCredits(id)
        machine.clock.advance(by: 15 * 60 - 1)
        await engine.loadResetCredits(id)
        #expect(machine.requests(to: Credits.codexList).count == 1)

        machine.clock.advance(by: 1)
        await engine.loadResetCredits(id)
        #expect(machine.requests(to: Credits.codexList).count == 2)
    }

    @Test func aListThatCannotBeReadSaysSoAndIsAskedForAgain() async throws {
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let failed = await engine.loadResetCredits(id)
        let line = try #require(machine.panel(failed).accounts.first?.resetCreditLine)
        #expect(line.statusText == "목록을 불러오지 못했어요")
        #expect(line.rows.isEmpty)

        await engine.loadResetCredits(id)
        #expect(machine.requests(to: Credits.codexList).count == 2)
    }

    @Test func noneLeftIsZeroAndDoesNotOpen() async throws {
        usage(credits: 0)
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let line = try #require(machine.panel(snapshot).accounts.first?.resetCreditLine)
        #expect(line.countText == "0개 남음")
        #expect(!line.canExpand)
    }

    @Test func noCountInTheAnswerDrawsNoLine() async {
        usage(credits: nil)
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine == nil)
    }

    @Test func aHiddenAccountsListIsNeverAskedFor() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        try machine.hide(".codex")
        await engine.settingsChanged()

        await engine.loadResetCredits(id)

        #expect(machine.requests(to: Credits.codexList).isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ClaudeResetGrantReadTests {
    let machine = FakeMachine()
    var id: String { machine.path(".claude") }

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Credits.claudeGrants, body: Fixture.capturedBody("claude-reset-grants.json"))
        machine.installClaude()
    }

    func grants(_ block: String) {
        machine.http.reply(to: Credits.claudeGrants, body: Credits.json(#"{"cedar_ember":"# + block + "}"))
    }

    @Test func grantsAreAskedForWithClaudeCodesUserAgentAndShowAsRows() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        let asked = machine.requests(to: Credits.claudeGrants)
        #expect(asked.count == 1)
        let usage = try #require(machine.requests(to: Claude.usageURL).first)
        var expected = usage.headers
        expected["User-Agent"] = "claude-cli/2.1.334 (external, cli)"
        #expect(asked.first?.headers == expected)
        #expect(usage.headers["User-Agent"] == "claude-code/2.1.69")
        #expect(machine.versionRuns == 1)

        let line = try #require(machine.panel(snapshot).accounts.first?.resetCreditLine)
        #expect(line.countText == "2개 남음")
        #expect(line.statusText == nil)
        #expect(line.rows.map(\.text) == ["주간 재설정 · 12월 16일 13:59까지", "Fable 재설정 · 3월 9일 16:59까지"])
        #expect(line.rows.map(\.confirmMessage) == [
            "주간·Fable 한도를 지금 채워요. 되돌릴 수 없어요.", "Fable 한도를 지금 채워요. 되돌릴 수 없어요.",
        ])
        #expect(line.rows.first?.confirmTitle == "claude의 한도를 지금 재설정할까요?")
    }

    /// Twelve refreshes five minutes apart ask once; the one at 60 minutes asks again.
    @Test func grantsAreAskedForAtMostOnceAnHour() async {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        for _ in 1...11 {
            machine.clock.advance(by: 5 * 60)
            await engine.refresh()
        }
        machine.clock.advance(by: 4 * 60)
        await engine.refresh()
        #expect(machine.requests(to: Credits.claudeGrants).count == 1, "59 minutes")

        machine.clock.advance(by: 60)
        await engine.refresh()
        #expect(machine.requests(to: Credits.claudeGrants).count == 2, "60 minutes")
        #expect(machine.versionRuns == 1)
    }

    @Test func notEligibleIsZero() async throws {
        grants(#"{"eligible":false,"ineligible_reason":"surface","grants":[]}"#)
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine?.countText == "0개 남음")
    }

    @Test(arguments: ["null", #"{"eligible":true,"grants":[{"id":"a","ends_at":null}]}"#])
    func aMissingBlockOrAMalformedGrantDrawsNoLine(_ block: String) async {
        grants(block)
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        #expect(snapshot.accounts.first?.resetCredits == nil)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine == nil)
    }

    @Test func aFailedReadDrawsNoLine() async {
        machine.http.reply(to: Credits.claudeGrants, status: 429, body: Data())
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine == nil)
    }

    /// An hourly read that fails after one that worked leaves the count and
    /// rows as they were, until a read works again.
    @Test(arguments: ["refused", "malformed"])
    func aFailedReadKeepsWhatTheLastGoodOneFound(_ failure: String) async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        if failure == "refused" {
            machine.http.reply(to: Credits.claudeGrants, status: 429, body: Data())
        } else {
            grants("null")
        }
        machine.clock.advance(by: 60 * 60)
        let failed = await engine.refresh()

        #expect(machine.requests(to: Credits.claudeGrants).count == 2)
        #expect(failed.accounts.first?.resetCredits == 2)
        let line = try #require(machine.panel(failed).accounts.first?.resetCreditLine)
        #expect(line.countText == "2개 남음")
        #expect(line.rows.map(\.text) == ["주간 재설정 · 12월 16일 13:59까지", "Fable 재설정 · 3월 9일 16:59까지"])

        grants(#"{"eligible":false,"ineligible_reason":"surface","grants":[]}"#)
        machine.clock.advance(by: 60 * 60)
        let worked = await engine.refresh()
        #expect(machine.panel(worked).accounts.first?.resetCreditLine?.countText == "0개 남음")
    }

    @Test func withoutClaudeNothingIsAskedAndNoLineIsDrawn() async {
        try? FileManager.default.removeItem(atPath: machine.home + "/.local/bin/claude")
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        #expect(machine.requests(to: Credits.claudeGrants).isEmpty)
        #expect(machine.panel(snapshot).accounts.first?.resetCreditLine == nil)
    }

    @Test func aHiddenAccountsGrantsAreNeverAskedFor() async throws {
        try machine.hide(".claude")
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.loadResetCredits(id)
        await engine.claimResetCredit(account: id, credit: "free_reset_oct_2026")
        #expect(machine.http.requests.isEmpty)
    }
}

/// How a grant becomes a row (spec 4.15): the kind, "×N", whether "사용" is on.
@Suite struct ClaudeResetGrantShapeTests {
    let now = FakeMachine.sampleMoment

    func items(_ grants: String) -> [ResetCreditItem]? {
        ClaudeResetGrants.parse(Credits.json(#"{"cedar_ember":{"eligible":true,"grants":["# + grants + "]}}"), now: now, log: RecordingLog())
    }

    func grant(_ id: String, _ fields: String = "", left: Int = 1, ends: String = "2026-12-20T00:00:00Z") -> String {
        #"{"id":"\#(id)","resets_left":\#(left),"ends_at":"\#(ends)","usable_now":true"# + (fields.isEmpty ? "" : "," + fields) + "}"
    }

    @Test func theKindIsDecidedAsClaudeCodeDecidesIt() throws {
        let kinds = try #require(items([
            grant("a", #""type":"full","gives_back_weekly":true"#),
            grant("b", #""type":"session""#),
            grant("c", #""clears":["five_hour"]"#),
            grant("d", #""clears":["seven_day"]"#),
            grant("e", #""clears":["five_hour","seven_day"]"#),
            grant("f", #""type":"weekly","label":"Full reset""#),
        ].joined(separator: ","))).map { ($0.id, $0.kind) }
        #expect(kinds.map(\.0) == ["b", "c", "d", "f", "a", "e"])
        #expect(kinds.map(\.1) == [.session, .session, .weekly, .weekly, .fable, .full])
    }

    @Test func rowsGoBySoonestEndThenKindThenID() throws {
        let order = try #require(items([
            grant("z", #""type":"weekly""#, ends: "2026-12-10T00:00:00Z"),
            grant("y", #""type":"full""#, ends: "2026-12-05T00:00:00Z"),
            grant("x", #""type":"session""#, ends: "2026-12-05T00:00:00Z"),
            grant("w", #""type":"session""#, ends: "2026-12-05T00:00:00Z"),
        ].joined(separator: ","))).map(\.id)
        #expect(order == ["w", "x", "y", "z"])
    }

    @Test func theCountAddsWhatIsLeftOfGrantsThatCanStillBeUsed() throws {
        let kept = try #require(items([
            grant("a", left: 3),
            grant("spent", left: 0),
            grant("ended", ends: "2026-11-30T00:00:00Z"),
            grant("later", #""starts_at":"2026-12-10T00:00:00Z""#),
        ].joined(separator: ",")))
        #expect(kept.map(\.id) == ["a"])
        #expect(kept.first?.count == 3)
    }

    @Test func useIsOnOnlyWhenUsableNowAndNotPaused() throws {
        let rows = try #require(items([
            grant("a"), grant("b", #""paused":true"#), #"{"id":"c","resets_left":1,"usable_now":false}"#,
        ].joined(separator: ",")))
        #expect(rows.map(\.isUsable) == [true, false, false])
        #expect(rows.last?.expiresAt == nil)

        let account = AccountSnapshot(provider: .claude, home: "/h", name: "claude", isDefault: true)
        let panelRows = rows.map { PanelResetCreditRow(item: $0, target: .init(account: account.id, service: .claude, owner: nil, login: nil, credit: $0.id, requestID: nil), accountName: account.name, provider: .claude, claiming: nil, timeZone: .gmt) }
        #expect(panelRows.map(\.isUseEnabled) == [true, false, false])
        #expect(panelRows.map(\.useAccessibilityName) == ["전체 재설정 · 12월 20일 00:00까지 사용", "지금은 쓸 수 없음", "지금은 쓸 수 없음"])
        #expect(panelRows.last?.text == "전체 재설정 · 만료 없음")
    }

    @Test func aGrantWithSeveralResetsIsOneRowWithItsCount() throws {
        let row = try #require(items(grant("a", #""gives_back_weekly":true"#, left: 3))?.first)
        let panel = PanelResetCreditRow(item: row, target: .init(account: "claude", service: .claude, owner: nil, login: nil, credit: row.id, requestID: nil), accountName: "claude", provider: .claude, claiming: nil, timeZone: .gmt)
        #expect(panel.kindText == "Fable 재설정 ×3")
    }

    @Test func theConfirmationNamesWhatAClaimRefills() {
        func refills(_ clears: [String]) -> String { PanelResetCreditRow.refills(provider: .claude, clears: clears) }
        #expect(refills(["seven_day", "five_hour"]) == "5시간·주간 한도")
        #expect(refills(["seven_day_overage_included"]) == "Fable 한도")
        #expect(refills(["five_hour", "something_new"]) == "사용 한도")
        #expect(refills([]) == "사용 한도")
        #expect(PanelResetCreditRow.refills(provider: .codex, clears: nil) == "5시간·주간 한도")
    }

    @Test func theVersionIsTheFirstDottedNumber() {
        #expect(ClaudeVersion.parse("2.1.334 (Claude Code)\n") == "2.1.334")
        #expect(ClaudeVersion.parse("claude 10.0.1-beta") == "10.0.1")
        #expect(ClaudeVersion.parse("Claude Code\n") == nil)
    }
}
