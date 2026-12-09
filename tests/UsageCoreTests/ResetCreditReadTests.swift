import Foundation
import Testing
@testable import UsageCore

/// Reading Reset Credits (native-menubar spec 4.15, AC-15; reset-highlight spec
/// 4.4, AC-7, AC-8): Codex's count from its usage answer, its list read quietly
/// at the first refresh and then once an hour (every 15 minutes while a read
/// fails or the list and the count disagree), and when the line is opened
/// unless a list read within 15 minutes is at hand; Claude's grants at most
/// once an hour, with Claude Code's User-Agent. Answers are client fixture
/// shapes, not measured ones.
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

    /// The list is read at the first refresh, with no line opened (spec 4.4),
    /// with the same request opening the line sends; opening it right after
    /// asks nothing.
    @Test func theCountComesFromUsageAndTheListIsReadAtTheFirstRefresh() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let refreshed = await engine.refresh()
        #expect(machine.requests(to: Credits.codexList).count == 1)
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

    /// The list the refresh read is the one opening the line uses for 15 minutes.
    @Test func aListReadWithinFifteenMinutesIsUsedAgain() async {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        #expect(machine.requests(to: Credits.codexList).count == 1)
        await engine.loadResetCredits(id)
        #expect(machine.requests(to: Credits.codexList).count == 1)
        machine.clock.advance(by: 15 * 60 - 1)
        await engine.loadResetCredits(id)
        #expect(machine.requests(to: Credits.codexList).count == 1)

        machine.clock.advance(by: 1)
        await engine.loadResetCredits(id)
        #expect(machine.requests(to: Credits.codexList).count == 2)
    }

    /// The refresh's failed read says nothing (spec 4.4); opening the line
    /// reads again at once and says so when that fails too.
    @Test func aListThatCannotBeReadSaysSoAndIsAskedForAgain() async throws {
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        #expect(machine.requests(to: Credits.codexList).count == 1)
        let failed = await engine.loadResetCredits(id)
        let line = try #require(machine.panel(failed).accounts.first?.resetCreditLine)
        #expect(line.statusText == "목록을 불러오지 못했어요")
        #expect(line.rows.isEmpty)

        await engine.loadResetCredits(id)
        #expect(machine.requests(to: Credits.codexList).count == 3)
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

    /// Once hidden, neither opening the line nor a refresh an hour later asks.
    @Test func aHiddenAccountsListIsNeverAskedFor() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let before = machine.requests(to: Credits.codexList).count
        try machine.hide(".codex")
        await engine.settingsChanged()

        await engine.loadResetCredits(id)
        machine.clock.advance(by: 60 * 60)
        await engine.refresh()

        #expect(machine.requests(to: Credits.codexList).count == before)
    }
}

/// Codex's list read with no line opened (reset-highlight spec 4.4, AC-7,
/// AC-8): at the first refresh, then at the first refresh an hour after the
/// last read; 15 minutes after the last try while a read fails or the list
/// and the count disagree. It never shows "불러오는 중…" or a failure, and a
/// failed one leaves the rows it had. Expected counts follow the spec's
/// timeline of refreshes five minutes apart.
@Suite(.timeLimit(.minutes(1))) struct CodexResetCreditBackgroundReadTests {
    let machine = FakeMachine()
    var id: String { machine.path(".codex") }
    var listReads: Int { machine.requests(to: Credits.codexList).count }

    init() {
        machine.makeCodexAccount(".codex", token: "cx")
        usage(credits: 2)
        machine.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
    }

    func usage(credits: Int) {
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": credits]])))
    }

    func line(_ snapshot: Snapshot) throws -> PanelResetCredits {
        try #require(machine.panel(snapshot).accounts.first?.resetCreditLine)
    }

    /// Refreshes `times` times, five minutes apart, the first five minutes from now.
    func refreshEveryFiveMinutes(_ engine: UsageEngine, times: Int) async {
        for _ in 0..<times {
            machine.clock.advance(by: 5 * 60)
            await engine.refresh()
        }
    }

    @Test func theListIsReadAtTheFirstRefreshThenOnceAnHour() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let first = await engine.refresh()
        #expect(listReads == 1, "first refresh")
        #expect(try line(first).rows.map(\.id) == ["credit-a", "credit-b"])
        #expect(try line(first).statusText == nil)

        await refreshEveryFiveMinutes(engine, times: 11)
        machine.clock.advance(by: 4 * 60)
        await engine.refresh()
        #expect(listReads == 1, "59 minutes")

        machine.clock.advance(by: 60)
        await engine.refresh()
        #expect(listReads == 2, "60 minutes")
    }

    @Test func noneLeftIsNeverRead() async {
        usage(credits: 0)
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await refreshEveryFiveMinutes(engine, times: 12)
        #expect(listReads == 0)
    }

    @Test func aHiddenAccountIsNeverRead() async throws {
        try machine.hide(".codex")
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await refreshEveryFiveMinutes(engine, times: 12)
        #expect(listReads == 0)
    }

    /// The list says 2, the usage answer 3: read again 15 minutes after the try.
    @Test func aListThatDisagreesWithTheCountIsReadAgainFifteenMinutesLater() async {
        usage(credits: 3)
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await refreshEveryFiveMinutes(engine, times: 2)
        #expect(listReads == 1, "10 minutes")

        await refreshEveryFiveMinutes(engine, times: 1)
        #expect(listReads == 2, "15 minutes")
    }

    @Test func aFailedReadSaysNothingAndIsTriedAgainFifteenMinutesLater() async throws {
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())
        let engine = UsageEngine(environment: machine.environment)
        let failed = await engine.refresh()
        #expect(listReads == 1)
        let list = try #require(failed.accounts.first?.resetCreditList)
        #expect(!list.isLoading && !list.loadFailed)
        #expect(try line(failed).statusText != "목록을 불러오지 못했어요")

        await refreshEveryFiveMinutes(engine, times: 2)
        #expect(listReads == 1, "10 minutes")

        await refreshEveryFiveMinutes(engine, times: 1)
        #expect(listReads == 2, "15 minutes")
    }

    /// While the hour's read is out and after it fails, the line keeps the
    /// rows it had, with no "불러오는 중…" or failure.
    @Test func aReadOutOrFailedKeepsTheRowsItHad() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.clock.advance(by: 60 * 60)
        machine.http.reply(to: Credits.codexList, .stall(machine.clock))

        let refresh = Task { await engine.refresh() }
        try await machine.waitUntil("the hour's read is out") { machine.clock.sleeperCount == 1 }
        let reading = try line(await engine.snapshot)
        #expect(reading.statusText == nil)
        #expect(reading.rows.map(\.id) == ["credit-a", "credit-b"])

        machine.clock.wakeEveryone()
        let failed = try line(try await machine.finish(refresh, "the read times out"))
        #expect(listReads == 2)
        #expect(failed.statusText == nil)
        #expect(failed.rows.map(\.id) == ["credit-a", "credit-b"])
    }

    /// A refresh while opening the line reads the list leaves that read alone:
    /// it asks nothing, and the opening's answer is the one shown.
    @Test func aRefreshWhileTheLineReadsItsListAsksNothing() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.clock.advance(by: 60 * 60)
        machine.http.reply(to: Credits.codexList, .stall(machine.clock))
        let opening = Task { await engine.loadResetCredits(id) }
        try await machine.waitUntil("the opening's read is out") { machine.clock.sleeperCount == 1 }

        _ = try await machine.finish(Task { await engine.refresh() }, "the refresh ends while the opening's read is out")
        #expect(listReads == 2)

        machine.clock.wakeEveryone()
        let opened = try line(try await machine.finish(opening, "the opening's read times out"))
        #expect(opened.statusText == "목록을 불러오지 못했어요")
    }

    /// A read the line started counts as a try (spec 4.4 (1)): with no list
    /// yet, the refreshes 5 and 10 minutes after the line's failed read ask
    /// nothing, and the one 15 minutes after asks.
    @Test func theLinesFailedReadCountsAsATry() async {
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.clock.advance(by: 15 * 60)
        await engine.loadResetCredits(id)
        #expect(listReads == 2)

        await refreshEveryFiveMinutes(engine, times: 2)
        #expect(listReads == 2, "10 minutes after the line's read")

        await refreshEveryFiveMinutes(engine, times: 1)
        #expect(listReads == 3, "15 minutes after the line's read")
    }

    /// Opening the line reads the list, and that read is still out when a
    /// refresh comes due for one (an hour since the list was read, 16 minutes
    /// since the opening asked). Overlapping reads show only the one started
    /// last, and the line's read is the one that started last: the refresh
    /// asks nothing, the line shows how its read ended rather than
    /// "불러오는 중…", and opening it again asks (spec 4.4, AC-8).
    @Test func aRefreshWhileTheLinesReadIsOutLeavesThatReadToEndTheLoading() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.clock.advance(by: 60 * 60)
        // A clock nothing moves holds the opening's read for as long as the test wants.
        let held = FakeClock(now: machine.clock.now())
        machine.http.reply(to: Credits.codexList, .stall(held))
        let opening = Task { await engine.loadResetCredits(id) }
        try await machine.waitUntil("the opening's read is out") { held.sleeperCount == 1 }
        machine.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))

        machine.clock.advance(by: 16 * 60)
        _ = try await machine.finish(Task { await engine.refresh() }, "the refresh ends while the opening's read is out")
        #expect(listReads == 2)

        held.wakeEveryone()
        let opened = try line(try await machine.finish(opening, "the opening's read times out"))
        #expect(opened.statusText == "목록을 불러오지 못했어요")

        let before = listReads
        let again = try line(await engine.loadResetCredits(id))
        #expect(listReads == before + 1)
        #expect(again.statusText == nil)
        #expect(again.rows.map(\.id) == ["credit-a", "credit-b"])
    }

    /// Another Codex account on the same folder drops the old list and its
    /// read times; the next refresh reads the new owner's list at once.
    @Test func anotherOwnersListIsDroppedAndReadAtTheNextRefresh() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.clock.advance(by: 60)
        machine.makeCodexAccount(".codex", token: "after", accountID: "second")
        machine.http.reply(to: Credits.codexList, bearer: "after", body: Credits.json(#"{"credits":[{"id":"credit-z","status":"available"}]}"#))

        let next = await engine.refresh()

        #expect(machine.requests(to: Credits.codexList).filter { $0.headers["Authorization"] == "Bearer after" }.count == 1)
        #expect(try line(next).rows.map(\.id) == ["credit-z"])
    }

    /// An Account shown again while a round runs is not read in that round:
    /// its list goes out only after its usage was read on its login now.
    @Test func anAccountShownAgainIsReadOnlyAfterItsUsage() async throws {
        machine.makeCodexAccount(".codex-work", token: "work")
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        try machine.hide(".codex")
        await engine.settingsChanged()
        machine.clock.advance(by: 60 * 60)
        let before = machine.http.requestCount
        let held = Box<Bool>()
        let http = machine.http
        machine.http.onSend { request in
            if request.url.absoluteString == Codex.usageURL && request.headers["Authorization"] == "Bearer work" && held.value == nil {
                held.set(true)
                http.holdReplies()
            }
        }
        let refresh = Task { await engine.refresh() }
        try await machine.waitUntil("the other account's usage read is out") { machine.http.heldCount == 1 }
        try SettingsStore(environment: machine.environment).update { $0.setShown(true, for: machine.path(".codex")) }
        await engine.settingsChanged()
        machine.http.releaseReplies()
        _ = try await machine.finish(refresh, "the refresh ends")

        let sent = Array(machine.http.requests.dropFirst(before)).filter { $0.headers["Authorization"] == "Bearer cx" }.map(\.url.absoluteString)
        #expect(sent == [Codex.usageURL, Credits.codexList])
    }
}

/// A failed read of Codex's list with a list read before it (reset-highlight
/// agreement c, spec 4.2, 6, AC-3): the chip keeps the step of the list before
/// it, while the popover says "목록을 불러오지 못했어요" and shows no rows.
/// Only a failed read with no list before it leaves the chip with no step.
/// Expected steps come from the spec's table: 168 hours or more and under 336
/// yellow.
@Suite(.timeLimit(.minutes(1))) struct CodexResetCreditFailedReadTests {
    let machine = FakeMachine()
    var id: String { machine.path(".codex") }
    var listReads: Int { machine.requests(to: Credits.codexList).count }
    static let tenDays: TimeInterval = 10 * 24 * 60 * 60

    init() {
        machine.makeCodexAccount(".codex", token: "cx")
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(extra: ["rate_limit_reset_credits": ["available_count": 2]])))
        let credits: [[String: Any]] = [
            ["id": "credit-0", "status": "available", "expires_at": NSNull()],
            ["id": "credit-1", "status": "available", "expires_at": ISO8601DateFormatter().string(from: FakeMachine.sampleMoment.addingTimeInterval(Self.tenDays))],
        ]
        machine.http.reply(to: Credits.codexList, body: try! JSONSerialization.data(withJSONObject: ["credits": credits]))
    }

    func line(_ snapshot: Snapshot) throws -> PanelResetCredits {
        try #require(machine.panel(snapshot).accounts.first?.resetCreditLine)
    }

    /// The refresh reads a list whose earliest credit is 10 days out; opening
    /// the popover 16 minutes later reads again and fails.
    @Test func openingThatFailsKeepsTheChipsStepAndShowsNoRows() async throws {
        let engine = UsageEngine(environment: machine.environment)
        #expect(try line(await engine.refresh()).chipLevel == .yellow)
        machine.clock.advance(by: 16 * 60)
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())

        let failed = try line(await engine.loadResetCredits(id))

        #expect(listReads == 2)
        #expect(failed.chipLevel == .yellow)
        #expect(failed.statusText == "목록을 불러오지 못했어요")
        #expect(failed.rows.isEmpty)
    }

    /// A credit gone by the time it is claimed reads the list again at once,
    /// and that read fails: the chip keeps its step, the popover says so, and
    /// opening it right after reads again although the list before is under
    /// 15 minutes old.
    @Test func theReadAfterAClaimThatFailsKeepsTheChipsStepAndIsAskedAgain() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        await engine.loadResetCredits(id)
        #expect(listReads == 1)
        machine.http.reply(to: Credits.codexConsume, body: Credits.json(#"{"code":"no_credit"}"#))
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())

        let claimed = try line(await engine.claimResetCredit(account: id, credit: "credit-1"))

        #expect(listReads == 2)
        #expect(claimed.chipLevel == .yellow)
        #expect(claimed.statusText == "목록을 불러오지 못했어요")
        #expect(claimed.rows.isEmpty)

        await engine.loadResetCredits(id)
        #expect(listReads == 3)
    }

    /// A read that works after the failed one brings the rows back.
    @Test func aReadThatWorksAfterAFailureShowsTheRowsAgain() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.clock.advance(by: 16 * 60)
        machine.http.reply(to: Credits.codexList, status: 500, body: Data())
        await engine.loadResetCredits(id)
        machine.http.reply(to: Credits.codexList, body: try! JSONSerialization.data(withJSONObject: ["credits": [["id": "credit-0", "status": "available", "expires_at": NSNull()]]]))

        let again = try line(await engine.loadResetCredits(id))

        #expect(listReads == 3)
        #expect(again.statusText == nil)
        #expect(again.rows.map(\.id) == ["credit-0"])
        #expect(again.chipLevel == .green)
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
