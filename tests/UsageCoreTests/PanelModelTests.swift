import Foundation
import Testing
@testable import UsageCore

/// The Usage Panel as a model: what each Account block, the warning line and
/// the footer say (AC-15, AC-16, AC-20), computed from a snapshot and a clock.
@Suite struct PanelModelTests {
    static let seoul = TimeZone(identifier: "Asia/Seoul")!

    /// A moment written in Seoul time, e.g. "2026-12-01 09:00:30".
    static func seoulTime(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = seoul
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text)!
    }

    /// 2026-12-01 09:00 in Seoul, a Tuesday.
    static let nine = seoulTime("2026-12-01 09:00:00")

    static func account(_ windows: [UsageWindow], name: String = "claude", provider: Provider = .claude, capturedAt: Date = nine, problem: AccountProblem? = nil) -> AccountSnapshot {
        var account = AccountSnapshot(provider: provider, home: "/home/." + name, name: name, isDefault: true, problem: problem)
        account.reading = UsageReading(provider: provider, plan: "Ultra", windows: windows, capturedAt: capturedAt)
        return account
    }

    static func panel(_ accounts: [AccountSnapshot], now: Date = nine, isRefreshing: Bool = false, lastRefreshAt: Date? = nil) -> PanelModel {
        PanelModel(snapshot: Snapshot(accounts: accounts, isRefreshing: isRefreshing, lastRefreshAt: lastRefreshAt), now: now, timeZone: seoul)
    }

    static func resetText(_ window: UsageWindow) -> String? {
        panel([account([window])]).accounts.first?.windows.first?.resetText
    }

    // MARK: Reset (AC-16)

    @Test(arguments: [
        ("2026-12-01 11:10:00", "2시간 10분 후"),
        ("2026-12-01 09:38:00", "38분 후"),
        ("2026-12-01 09:00:30", "곧"),
    ])
    func aSessionWindowShowsTheTimeLeftUntilItsReset(reset: String, text: String) {
        #expect(Self.resetText(UsageWindow(id: UsageWindow.sessionID, used: 10, resetsAt: Self.seoulTime(reset))) == text)
    }

    @Test func everyOtherWindowShowsTheLocalWeekdayAndTimeOfItsReset() {
        let reset = Self.seoulTime("2026-12-07 03:59:00")

        #expect(Self.resetText(UsageWindow(id: UsageWindow.weeklyID, used: 10, resetsAt: reset)) == "월 03:59")
        #expect(Self.resetText(UsageWindow(id: UsageWindow.modelScopedID("Fable"), label: "Fable", used: 10, resetsAt: reset)) == "월 03:59")
        #expect(Self.resetText(UsageWindow(id: UsageWindow.lengthID(172_800), label: "2일", used: 10, resetsAt: reset)) == "월 03:59")
    }

    @Test func theWeekdayAndTimeFollowTheGivenTimeZone() {
        let window = UsageWindow(id: UsageWindow.weeklyID, used: 10, resetsAt: Self.seoulTime("2026-12-07 03:59:00"))
        let utc = PanelModel(snapshot: Snapshot(accounts: [Self.account([window])]), now: Self.nine, timeZone: TimeZone(identifier: "UTC")!)

        #expect(utc.accounts.first?.windows.first?.resetText == "일 18:59")
    }

    @Test func aWindowWithNoKnownResetLeavesTheResetBlank() {
        #expect(Self.resetText(UsageWindow(id: UsageWindow.sessionID, used: 10)) == "")
        #expect(Self.resetText(UsageWindow(id: UsageWindow.weeklyID, used: 10)) == "")
    }

    // MARK: Window rows (AC-15)

    @Test func windowRowsRunSessionWeeklyModelScopedThenLengthWindows() {
        let block = Self.panel([Self.account([
            UsageWindow(id: UsageWindow.lengthID(172_800), label: "2일", used: 0),
            UsageWindow(id: UsageWindow.modelScopedID("Fable"), label: "Fable", used: 0),
            UsageWindow(id: UsageWindow.weeklyID, used: 28),
            UsageWindow(id: UsageWindow.modelScopedID("Opus"), label: "Opus", used: 0),
            UsageWindow(id: UsageWindow.sessionID, used: 36),
        ])]).accounts[0]

        #expect(block.windows.map(\.name) == ["5시간", "주간", "Fable", "Opus", "2일"])
        #expect(block.windows.map(\.percentText) == ["64%", "72%", "100%", "100%", "100%"])
    }

    @Test(arguments: [(0.0, 104.0), (50.0, 52.0), (98.0, 5.0), (100.0, 5.0), (95.0, 5.2)])
    func aBarIsAsLongAsTheShareLeftButNeverShorterThanFivePoints(used: Double, length: Double) {
        let row = Self.panel([Self.account([UsageWindow(id: UsageWindow.weeklyID, used: used)])]).accounts[0].windows[0]

        #expect(abs(row.barLength(track: 104) - length) < 0.0001)
    }

    @Test func aStaleReadingIsGreyWithATildeOnEveryRow() {
        let account = Self.account([UsageWindow(id: UsageWindow.sessionID, used: 58), UsageWindow(id: UsageWindow.weeklyID, used: 82)], capturedAt: Self.nine.addingTimeInterval(-16 * 60))

        let rows = Self.panel([account]).accounts[0].windows

        #expect(rows.map(\.percentText) == ["~42%", "~18%"])
        #expect(rows.map(\.tone) == [.stale, .stale])
    }

    /// The warning line already says how old the value is, so the rows drop
    /// the "~" and stay grey.
    @Test(arguments: [
        (AccountProblem.loginExpired, "16분 전 값 · 로그인 만료"),
        (AccountProblem.connectionFailed, "16분 전 값 · 연결 안 됨"),
        (AccountProblem.unreadableResponse, "16분 전 값 · 응답 오류"),
    ])
    func aStaleReadingUnderAWarningLineIsGreyWithoutATilde(problem: AccountProblem, warning: String) {
        let account = Self.account([UsageWindow(id: UsageWindow.sessionID, used: 58), UsageWindow(id: UsageWindow.weeklyID, used: 82)], capturedAt: Self.nine.addingTimeInterval(-16 * 60), problem: problem)

        let block = Self.panel([account]).accounts[0]

        #expect(block.warning?.text == warning)
        #expect(block.windows.map(\.percentText) == ["42%", "18%"])
        #expect(block.windows.map(\.tone) == [.stale, .stale])
    }

    @Test func aFreshReadingTakesTheColourStepOfItsShareLeft() {
        let account = Self.account([UsageWindow(id: UsageWindow.sessionID, used: 50), UsageWindow(id: UsageWindow.weeklyID, used: 91)], capturedAt: Self.nine.addingTimeInterval(-14 * 60))

        #expect(Self.panel([account]).accounts[0].windows.map(\.tone) == [.level(.green), .level(.red)])
    }

    // MARK: Rows, resets and the Plan chip from one reading

    /// Every Window gets a row with its reset: Session 18 used resetting in
    /// two hours, Weekly 39 and Fable 95 used resetting in three days.
    @Test func theOldDropdownsWindowListBecomesRowsWithTheirResets() {
        let three = Self.nine.addingTimeInterval(72 * 3600)
        let block = Self.panel([Self.account([
            UsageWindow(id: UsageWindow.sessionID, used: 18, resetsAt: Self.nine.addingTimeInterval(2 * 3600)),
            UsageWindow(id: UsageWindow.weeklyID, used: 39, resetsAt: three),
            UsageWindow(id: UsageWindow.modelScopedID("Fable"), label: "Fable", used: 95, resetsAt: three),
        ])]).accounts[0]

        #expect(block.name == "claude" && block.plan == "Ultra")
        #expect(block.windows.map(\.name) == ["5시간", "주간", "Fable"])
        #expect(block.windows.map(\.percentText) == ["82%", "61%", "5%"])
        #expect(block.windows.map(\.resetText) == ["2시간 후", "금 09:00", "금 09:00"])
    }

    /// Past its reset a Window has refilled, so it reads as all left, no countdown.
    @Test func aWindowWhoseResetHasPassedReadsFullyLeftWithNoReset() {
        let account = Self.account([UsageWindow(id: UsageWindow.sessionID, used: 18, resetsAt: Self.nine.addingTimeInterval(2 * 3600))])

        let row = Self.panel([account], now: Self.nine.addingTimeInterval(3 * 3600)).accounts[0].windows[0]

        #expect(row.percentText == "~100%")
        #expect(row.resetText == "")
    }

    /// The Plan chip is plain text: a name with `|` or other punctuation
    /// reaches it exactly as the answer gave it.
    @Test func aPlanNameReachesItsChipUnchanged() {
        var account = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 10)])
        account.reading?.plan = "Max | Team"

        #expect(Self.panel([account]).accounts[0].plan == "Max | Team")
    }

    // MARK: Warning line (AC-15)

    static func warning(_ problem: AccountProblem?, minutesOld: Double?) -> PanelWarning? {
        var account = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 10)], capturedAt: nine.addingTimeInterval(-(minutesOld ?? 0) * 60), problem: problem)
        if minutesOld == nil { account.reading = nil }
        return panel([account]).accounts[0].warning
    }

    @Test func anExpiredLoginWarnsAtOnceWithTheAgeOfTheValueShown() {
        let warning = Self.warning(.loginExpired, minutesOld: 3)

        #expect(warning?.text == "3분 전 값 · 로그인 만료")
        #expect(warning?.kind == .loginExpired)
        #expect(warning?.offersRelogin == true)
    }

    @Test func anExpiredLoginWithNoReadingAtAllSaysOnlyThat() {
        #expect(Self.warning(.loginExpired, minutesOld: nil)?.text == "로그인 만료")
        #expect(Self.panel([Self.account([], problem: .loginExpired)]).accounts[0].loadingText == nil)
    }

    @Test func aFailedConnectionWarnsOnlyOnceTheValueIsStale() {
        #expect(Self.warning(.connectionFailed, minutesOld: 14) == nil)
        #expect(Self.warning(.connectionFailed, minutesOld: 15) == nil)
        #expect(Self.warning(.connectionFailed, minutesOld: 16)?.text == "16분 전 값 · 연결 안 됨")
        #expect(Self.warning(.connectionFailed, minutesOld: 16)?.offersRelogin == false)
    }

    @Test func anUnreadableAnswerWarnsOnlyOnceTheValueIsStale() {
        #expect(Self.warning(.unreadableResponse, minutesOld: 14) == nil)
        #expect(Self.warning(.unreadableResponse, minutesOld: 17)?.text == "17분 전 값 · 응답 오류")
    }

    @Test(arguments: [(17.0, "17분 전"), (120.0, "2시간 전"), (179.0, "2시간 전"), (3 * 1440.0, "3일 전")])
    func theValuesAgeIsWrittenInItsLargestWholeUnit(minutes: Double, age: String) {
        #expect(Self.warning(.connectionFailed, minutesOld: minutes)?.text == age + " 값 · 연결 안 됨")
    }

    @Test func aStaleValueWithNothingFailedYetHasNoWarning() {
        #expect(Self.warning(nil, minutesOld: 30) == nil)
    }

    @Test func theWarningTriangleIsOrangeInBothAppearances() {
        #expect(Palette.warning(.dark) == RGB(hex: "F5A97A"))
        #expect(Palette.warning(.light) == RGB(hex: "A74D19"))
    }

    // MARK: Footer (AC-20)

    @Test func theFooterSaysHowLongAgoTheLastRefreshFinished() {
        #expect(Self.panel([], lastRefreshAt: Self.nine.addingTimeInterval(-59)).footer.status == "방금 갱신")
        #expect(Self.panel([], lastRefreshAt: Self.nine.addingTimeInterval(-60)).footer.status == "1분 전 갱신")
        #expect(Self.panel([], lastRefreshAt: Self.nine.addingTimeInterval(-7 * 60 - 30)).footer.status == "7분 전 갱신")
    }

    @Test func whileARefreshRunsTheFooterSaysSoAndTheButtonSpins() {
        let footer = Self.panel([], isRefreshing: true, lastRefreshAt: Self.nine.addingTimeInterval(-600)).footer

        #expect(footer.status == "갱신 중…")
        #expect(footer.isRefreshing)
        #expect(!Self.panel([], lastRefreshAt: Self.nine).footer.isRefreshing)
    }

    @Test func theFooterButtonsHaveNames() {
        #expect(PanelFooter.refreshName == "새로 고침")
        #expect(PanelFooter.quitName == "종료")
    }

    // MARK: Accessibility (AC-32, menu bar and panel)

    @Test func aWindowRowReadsAsNameShareLeftAndReset() {
        let rows = Self.panel([Self.account([
            UsageWindow(id: UsageWindow.sessionID, used: 36, resetsAt: Self.seoulTime("2026-12-01 11:10:00")),
            UsageWindow(id: UsageWindow.weeklyID, used: 28, resetsAt: Self.seoulTime("2026-12-07 03:59:00")),
            UsageWindow(id: UsageWindow.modelScopedID("Fable"), label: "Fable", used: 0),
        ])]).accounts[0].windows

        #expect(rows.map(\.accessibilityLabel) == [
            "5시간, 64% 남음, 2시간 10분 후 재설정",
            "주간, 72% 남음, 월 03:59 재설정",
            "Fable, 100% 남음",
        ])
    }

    @Test func aStaleRowSaysHowOldItsValueIs() {
        let account = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 28)], capturedAt: Self.nine.addingTimeInterval(-17 * 60))

        #expect(Self.panel([account]).accounts[0].windows[0].accessibilityLabel == "주간, 72% 남음, 17분 전 값")
    }

    @Test func theMenuBarItemNamesEveryShownAccountAndItsWeeklyShareLeft() {
        var sub = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 92)], name: "claude-sub", capturedAt: Self.nine.addingTimeInterval(-17 * 60))
        sub.isDefault = false
        var hidden = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 50)], name: "codex", provider: .codex)
        hidden.isHidden = true
        let accounts = [
            Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 28)]),
            sub,
            hidden,
            Self.account([UsageWindow(id: UsageWindow.sessionID, used: 10)], name: "codex-work", provider: .codex),
        ]

        let label = MenuBarAccessibility.label(snapshot: Snapshot(accounts: accounts), now: Self.nine)

        #expect(label == "AI 사용량, claude 주간 72% 남음, claude-sub 주간 8% 남음 17분 전 값, codex-work 주간 값 없음")
        #expect(MenuBarAccessibility.label(snapshot: Snapshot(), now: Self.nine) == "AI 사용량")
    }

    // MARK: Empty panel

    @Test func withNoAccountFoundThePanelSaysSo() {
        let panel = Self.panel([])

        #expect(panel.accounts.isEmpty)
        #expect(panel.emptyMessage == "계정을 찾지 못했어요. 설정에서 계정을 추가하세요.")
    }

    @Test func whileTheFirstSearchForAccountsRunsThePanelSaysNothingIsMissing() {
        let panel = PanelModel(snapshot: Snapshot(isFindingAccounts: true), now: Self.nine, timeZone: TimeZone(identifier: "Asia/Seoul")!)

        #expect(panel.accounts.isEmpty)
        #expect(panel.emptyMessage == nil)
        #expect(panel.emptyAction == nil)
        #expect(panel.footer.status == "")
    }

    @Test func withEveryAccountHiddenThePanelSaysSo() {
        var hidden = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 10)])
        hidden.isHidden = true

        let panel = Self.panel([hidden])

        #expect(panel.accounts.isEmpty)
        #expect(panel.emptyMessage == "모든 계정을 숨겼어요.")
        #expect(Self.panel([Self.account([])]).emptyMessage == nil)
    }

    // MARK: Account blocks from a refresh (AC-15)

    @Suite(.timeLimit(.minutes(1))) struct FromTheEngine {
        let machine = FakeMachine()

        init() {
            machine.makeClaudeAccount(".claude", token: "main")
            machine.makeClaudeAccount(".claude-sub", token: "sub")
            machine.makeCodexAccount(".codex", token: "cx")
            machine.makeCodexAccount(".codex-work", token: "work")
            machine.writeJSON(["oauthAccount": ["emailAddress": "main@example.com"]], to: machine.path(".claude.json"))
            machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
            machine.http.reply(to: Claude.usageURL, bearer: "sub", body: MultiAccountTests.claudeWeekly(92))
            machine.http.reply(to: Codex.usageURL, bearer: "cx", body: Fixture.capturedBody("codex-usage-1.json"))
            var work = CodexUsageTests.answer(primary: CodexUsageTests.window(used: 40))
            work["rate_limit_reset_credits"] = ["available_count": 0]
            machine.http.reply(to: Codex.usageURL, bearer: "work", body: Fixture.body(work))
        }

        func panel(_ snapshot: Snapshot) -> PanelModel {
            PanelModel(snapshot: snapshot, now: machine.clock.now(), timeZone: PanelModelTests.seoul)
        }

        @Test func everyAccountHasAHeadOfNameEmailAndPlanInTheUsersOrder() async {
            let blocks = panel(await UsageEngine(environment: machine.environment).refresh()).accounts

            #expect(blocks.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
            #expect(blocks.map(\.badge) == [nil, "S", nil, "W"])
            #expect(blocks[0].email == "main@example.com")
            #expect(blocks[0].plan == "Ultra")
            #expect(blocks[2].plan == "Pro 100")
        }

        @Test func theMeasuredClaudeAnswerShowsWeeklyThenFableWithTheirResets() async {
            let claude = panel(await UsageEngine(environment: machine.environment).refresh()).accounts[0]

            #expect(claude.windows.map(\.name) == ["주간", "Fable"])
            #expect(claude.windows.map(\.percentText) == ["69%", "100%"])
            #expect(claude.windows.allSatisfy { !$0.resetText.isEmpty })
        }

        @Test func resetCreditsShowHowManyAreLeftIncludingZeroAndOnlyWhereTheAnswerHasThem() async {
            let blocks = panel(await UsageEngine(environment: machine.environment).refresh()).accounts

            #expect(blocks.map(\.resetCredits) == [nil, nil, "1개 남음", "0개 남음"])
            #expect(PanelAccount.resetCreditsTitle == "한도 재설정")
        }

        @Test func beforeTheFirstReadingEveryBlockSaysItIsLoading() async {
            let blocks = panel(await UsageEngine(environment: machine.environment).restore()).accounts

            #expect(blocks.map(\.loadingText) == Array(repeating: "불러오는 중…", count: 4))
            #expect(blocks.allSatisfy { $0.windows.isEmpty && $0.plan == nil })
        }

        @Test func aRejectedLoginWarnsAtOnceAfterARefresh() async {
            machine.http.reply(to: Claude.usageURL, bearer: "sub", status: 401, body: Data())

            let blocks = panel(await UsageEngine(environment: machine.environment).refresh()).accounts

            #expect(blocks.map(\.warning?.text) == [nil, "로그인 만료", nil, nil])
        }

        /// The refresh button and ⌘R both call the scheduler's manual entry point.
        @Test func pressingRefreshAgainWhileOneRunsAddsNoRequestAndTheFooterKeepsSpinning() async throws {
            let scheduler = RefreshScheduler(engine: UsageEngine(environment: machine.environment), clock: machine.clock)
            machine.http.holdReplies()

            let first = Task { await scheduler.refreshNow() }
            try await machine.waitUntil("the first refresh's four requests are out") { machine.http.heldCount == 4 }
            // The second press must come back while the replies are held; a
            // broken guard sends requests that are held too, and the bounded
            // wait lets them go and fails instead of hanging.
            let again = try await machine.finish(Task { await scheduler.refreshNow() }, "the second press comes back at once")
            let requestsWhileRunning = machine.http.requestCount
            machine.http.releaseReplies()
            let (during, finished) = (panel(again).footer, await first.value)

            #expect(requestsWhileRunning == 4)
            // Codex's list, which the refresh reads after the limits (reset-highlight spec 4.4), is left out.
            #expect(machine.http.requests.filter { $0.url.absoluteString != Credits.codexList }.count == 4)
            #expect(during.status == "갱신 중…" && during.isRefreshing)
            #expect(panel(finished).footer.status == "방금 갱신")
            #expect(!panel(finished).footer.isRefreshing)
        }

        @Test func aHiddenAccountHasNoBlock() async throws {
            try SettingsStore(environment: machine.environment).save(AppSettings(accounts: [machine.path(".claude-sub"): AccountSettings(isHidden: true)]))

            #expect(panel(await UsageEngine(environment: machine.environment).refresh()).accounts.map(\.name) == ["claude", "codex", "codex-work"])
        }
    }
}

extension PanelModelTests {
    /// Grey and "~" are not read out, so a stale value says its age even with
    /// no Weekly Window to name.
    @Test func theMenuBarItemGivesTheAgeOfAStaleValueWithoutAWeeklyWindow() {
        let stale = Self.account([UsageWindow(id: UsageWindow.sessionID, used: 10)], name: "codex-work", provider: .codex, capturedAt: Self.nine.addingTimeInterval(-17 * 60))
        let loading = AccountSnapshot(provider: .claude, home: "/home/.claude", name: "claude", isDefault: true)

        let label = MenuBarAccessibility.label(snapshot: Snapshot(accounts: [loading, stale]), now: Self.nine)

        #expect(label == "AI 사용량, claude 주간 값 없음, codex-work 주간 값 없음 17분 전 값")
    }

    /// Two Accounts may wear one name; their buttons then say which folder.
    @Test func reloginButtonsOfTwoAccountsWithOneNameSayWhichFolder() {
        let accounts = [
            AccountSnapshot(provider: .claude, home: "/home/.claude-a", name: "work", isDefault: false, problem: .loginExpired),
            AccountSnapshot(provider: .codex, home: "/home/.codex-b", name: "work", isDefault: false, problem: .loginExpired),
            AccountSnapshot(provider: .claude, home: "/home/.claude-sub", name: "claude-sub", isDefault: false, problem: .loginExpired),
        ]

        let names = Self.panel(accounts).accounts.map { $0.warning?.reloginName }

        #expect(names == ["work (/home/.claude-a) 다시 로그인", "work (/home/.codex-b) 다시 로그인", "claude-sub 다시 로그인"])
    }
}
