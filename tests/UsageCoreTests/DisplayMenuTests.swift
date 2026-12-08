import Foundation
import Testing
@testable import UsageCore

/// The display section's two menus (spec 4.8, 4.15 "표시", AC-12, AC-16,
/// AC-26, AC-32): "사용량 표시" turns every shown share into the share used,
/// "재설정 시각" picks how every Reset is written. Both reach the menu bar,
/// the Window rows and what VoiceOver reads, and are kept in the settings file.
@Suite struct DisplayMenuTests {
    static let nine = PanelModelTests.nine
    static let seoul = PanelModelTests.seoul
    static func at(_ text: String) -> Date { PanelModelTests.seoulTime(text) }

    /// used 27.4: 72% left (rounded down), so 28% used, the two adding to 100.
    static func snapshot() -> Snapshot {
        let claude = PanelModelTests.account([
            UsageWindow(id: UsageWindow.sessionID, used: 64.5, resetsAt: at("2026-12-01 11:10:00")),
            UsageWindow(id: UsageWindow.weeklyID, used: 27.4, resetsAt: at("2026-12-07 03:59:00")),
        ])
        return Snapshot(accounts: [claude])
    }

    static func panel(_ display: PanelDisplay, snapshot: Snapshot = snapshot()) -> PanelModel {
        PanelModel(snapshot: snapshot, now: nine, timeZone: seoul, display: display)
    }

    // MARK: Share shown

    @Test func theMenuBarShowsTheShareLeftByDefaultAndTheShareUsedWhenPicked() {
        let left = MenuBarModel(snapshot: Self.snapshot(), now: Self.nine)
        let used = MenuBarModel(snapshot: Self.snapshot(), now: Self.nine, usageShown: .used)

        #expect(left.items.map(\.text) == ["72%"])
        #expect(used.items.map(\.text) == ["28%"])
        // The colour step stays the one of the share left.
        #expect(used.items.map(\.tone) == [.level(UsageLevel(left: 72))])
        #expect(used.items.map(\.tone) == left.items.map(\.tone))
    }

    @Test func aStaleMenuBarValueKeepsItsTildeInEitherMode() {
        var snapshot = Self.snapshot()
        snapshot.accounts[0].reading?.capturedAt = Self.nine.addingTimeInterval(-17 * 60)
        let used = MenuBarModel(snapshot: snapshot, now: Self.nine, usageShown: .used)

        #expect(used.items.map(\.text) == ["~28%"])
        #expect(used.items.map(\.tone) == [.stale])
    }

    @Test(arguments: [0.0, 0.4, 27.4, 49.5, 50.0, 99.6, 100.0])
    func theShareUsedAndTheShareLeftAlwaysAddUpTo100(used: Double) throws {
        let snapshot = Snapshot(accounts: [PanelModelTests.account([UsageWindow(id: UsageWindow.weeklyID, used: used)])])
        let leftText = try #require(MenuBarModel(snapshot: snapshot, now: Self.nine).items.first?.text)
        let usedText = try #require(MenuBarModel(snapshot: snapshot, now: Self.nine, usageShown: .used).items.first?.text)
        let left = try #require(Int(leftText.dropLast()))
        let shownUsed = try #require(Int(usedText.dropLast()))

        #expect(left + shownUsed == 100)
        let row = try #require(Self.panel(PanelDisplay(usageShown: .used), snapshot: snapshot).accounts.first?.windows.first)
        #expect(row.share == shownUsed)
        #expect(row.shareLeft == left)
    }

    @Test func theWindowRowShowsTheShareUsedAndItsBarFillsByIt() throws {
        let left = try #require(Self.panel(PanelDisplay()).accounts.first?.windows)
        let used = try #require(Self.panel(PanelDisplay(usageShown: .used)).accounts.first?.windows)

        #expect(left.map(\.percentText) == ["35%", "72%"])
        #expect(used.map(\.percentText) == ["65% 사용", "28% 사용"])
        #expect(left.map { $0.barLength(track: 100) } == [35, 72])
        #expect(used.map { $0.barLength(track: 100) } == [65, 28])
        #expect(used.map(\.tone) == left.map(\.tone))
    }

    @Test func aStaleRowKeepsItsTildeWhenShowingTheShareUsed() throws {
        var snapshot = Self.snapshot()
        snapshot.accounts[0].reading?.capturedAt = Self.nine.addingTimeInterval(-17 * 60)
        let used = try #require(Self.panel(PanelDisplay(usageShown: .used), snapshot: snapshot).accounts.first?.windows)

        #expect(used.map(\.percentText) == ["~65% 사용", "~28% 사용"])
    }

    @Test func voiceOverReadsTheShareThePanelShows() throws {
        let left = try #require(Self.panel(PanelDisplay()).accounts.first?.windows.last)
        let used = try #require(Self.panel(PanelDisplay(usageShown: .used)).accounts.first?.windows.last)

        #expect(left.accessibilityLabel == "주간, 72% 남음, 월 03:59 재설정")
        #expect(used.accessibilityLabel == "주간, 28% 사용, 월 03:59 재설정")
        #expect(MenuBarAccessibility.label(snapshot: Self.snapshot(), now: Self.nine) == "AI 사용량, claude 주간 72% 남음")
        #expect(MenuBarAccessibility.label(snapshot: Self.snapshot(), now: Self.nine, usageShown: .used) == "AI 사용량, claude 주간 28% 사용")
    }

    // MARK: Reset times (AC-16)

    static func window(_ id: String, resetsAt: String?) -> UsageWindow {
        UsageWindow(id: id, used: 10, resetsAt: resetsAt.map { at($0) })
    }

    static func reset(_ id: String, _ at: String?, _ style: ResetTimes) -> String {
        ResetFormat.text(for: window(id, resetsAt: at), now: nine, timeZone: seoul, style: style)
    }

    @Test func automaticCountsDownTheSessionAndDatesTheRest() {
        #expect(Self.reset(UsageWindow.sessionID, "2026-12-01 11:10:00", .automatic) == "2시간 10분 후")
        #expect(Self.reset(UsageWindow.sessionID, "2026-12-01 09:38:00", .automatic) == "38분 후")
        #expect(Self.reset(UsageWindow.sessionID, "2026-12-01 09:00:30", .automatic) == "곧")
        #expect(Self.reset(UsageWindow.weeklyID, "2026-12-07 03:59:00", .automatic) == "월 03:59")
    }

    @Test func timeLeftCountsDownEveryWindowInDaysAndHoursPastADay() {
        #expect(Self.reset(UsageWindow.weeklyID, "2026-12-07 03:59:00", .timeLeft) == "5일 18시간 후")
        #expect(Self.reset(UsageWindow.weeklyID, "2026-12-04 09:00:00", .timeLeft) == "3일 후")
        #expect(Self.reset(UsageWindow.modelScopedID("fable"), "2026-12-02 08:59:00", .timeLeft) == "23시간 59분 후")
        #expect(Self.reset(UsageWindow.sessionID, "2026-12-01 11:10:00", .timeLeft) == "2시간 10분 후")
        #expect(Self.reset(UsageWindow.sessionID, "2026-12-01 09:00:30", .timeLeft) == "곧")
    }

    @Test func clockTimeDatesEveryWindowAndSaysTodayForToday() {
        #expect(Self.reset(UsageWindow.sessionID, "2026-12-01 11:10:00", .clockTime) == "오늘 11:10")
        #expect(Self.reset(UsageWindow.weeklyID, "2026-12-01 23:59:00", .clockTime) == "오늘 23:59")
        #expect(Self.reset(UsageWindow.sessionID, "2026-12-02 00:10:00", .clockTime) == "수 00:10")
        #expect(Self.reset(UsageWindow.weeklyID, "2026-12-07 03:59:00", .clockTime) == "월 03:59")
    }

    @Test(arguments: ResetTimes.allCases)
    func anUnknownResetStaysBlankInEveryStyle(style: ResetTimes) {
        #expect(Self.reset(UsageWindow.weeklyID, nil, style) == "")
        #expect(Self.reset(UsageWindow.sessionID, nil, style) == "")
    }

    @Test func thePickedStyleReachesEveryRowAndItsSpokenName() throws {
        let rows = try #require(Self.panel(PanelDisplay(resetTimes: .clockTime)).accounts.first?.windows)

        #expect(rows.map(\.resetText) == ["오늘 11:10", "월 03:59"])
        #expect(rows.first?.accessibilityLabel == "5시간, 35% 남음, 오늘 11:10 재설정")
        let countdown = try #require(Self.panel(PanelDisplay(resetTimes: .timeLeft)).accounts.first?.windows)
        #expect(countdown.map(\.resetText) == ["2시간 10분 후", "5일 18시간 후"])
    }

    // MARK: The settings file (AC-26)

    @Test func bothMenusDefaultToLeftAndAutomatic() {
        #expect(PanelDisplay().usageShown == .left)
        #expect(PanelDisplay().resetTimes == .automatic)
        #expect(UsageShown.allCases.map(\.menuName) == ["남은 양", "사용한 양"])
        #expect(PanelDisplay().usageShown.menuName == "남은 양")
        #expect(ResetTimes.allCases.map(\.label) == ["자동", "남은 시간", "정확한 시각"])
        #expect(PanelDisplay.usageShownTitle == "사용량 표시")
        #expect(PanelDisplay.resetTimesTitle == "재설정 시각")
    }

    @Test func bothPicksAreSavedAndReadBackAfterARestart() throws {
        let machine = FakeMachine()
        try SettingsStore(environment: machine.environment).update {
            $0.display.usageShown = .used
            $0.display.resetTimes = .clockTime
        }

        let restarted = SettingsStore(environment: machine.environment).load()

        #expect(restarted.display == PanelDisplay(usageShown: .used, resetTimes: .clockTime))
        let rows = try #require(Self.panel(restarted.display).accounts.first?.windows)
        #expect(rows.map(\.percentText) == ["65% 사용", "28% 사용"])
        #expect(rows.map(\.resetText) == ["오늘 11:10", "월 03:59"])
    }

    @Test func aMissingOrUnknownPickIsTheDefaultAndKeepsTheRest() throws {
        let decode = { (json: String) in try JSONDecoder().decode(PanelDisplay.self, from: Data(json.utf8)) }

        #expect(try decode(#"{"email": false}"#) == PanelDisplay(email: false))
        #expect(try decode(#"{"email": false, "usageShown": "spent", "resetTimes": 3}"#) == PanelDisplay(email: false))
        #expect(try decode(#"{"usageShown": "used", "resetTimes": "timeLeft"}"#) == PanelDisplay(usageShown: .used, resetTimes: .timeLeft))
    }

    @Test func theSavedFileNamesBothPicks() throws {
        let data = try JSONEncoder().encode(PanelDisplay(usageShown: .used, resetTimes: .clockTime))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["usageShown"] as? String == "used")
        #expect(object["resetTimes"] as? String == "clockTime")
    }
}

/// The Reset Credit chip and the popover it opens (spec 4.15 "한도 재설정",
/// AC-15, AC-39, state 16). The app draws these strings as given.
@Suite struct ResetCreditPopoverTests {
    static let nine = PanelModelTests.nine
    static let seoul = PanelModelTests.seoul
    static func at(_ text: String) -> Date { PanelModelTests.seoulTime(text) }

    static func line(_ items: [ResetCreditItem]?, count: Int?, provider: Provider = .codex, loading: Bool = false, failed: Bool = false) -> PanelResetCredits? {
        var account = PanelModelTests.account([UsageWindow(id: UsageWindow.weeklyID, used: 10)], name: provider.rawValue, provider: provider)
        account.resetCredits = count
        account.resetCreditList = ResetCreditList(items: items)
        account.resetCreditList.isLoading = loading
        account.resetCreditList.loadFailed = failed
        return PanelModel(snapshot: Snapshot(accounts: [account]), now: nine, timeZone: seoul).accounts.first?.resetCreditLine
    }

    @Test func theChipCountsWhatIsLeftAndOpensFromOne() throws {
        let two = try #require(Self.line([], count: 2))
        let zero = try #require(Self.line([], count: 0))

        #expect(two.chipText == "2회 사용 가능")
        #expect(two.isChipEnabled)
        #expect(two.accessibilityLabel == "한도 재설정 2회 사용 가능")
        #expect(zero.chipText == "0회")
        #expect(zero.accessibilityLabel == "한도 재설정 0회 사용 가능")
        #expect(!zero.isChipEnabled)
    }

    @Test func aCountNotKnownHasNoChip() {
        #expect(Self.line(nil, count: nil) == nil)
        #expect(Self.line(nil, count: nil, provider: .claude) == nil)
    }

    @Test func eachRowIsNumberedWithItsKindExpiryAndTimeLeft() throws {
        let line = try #require(Self.line([
            ResetCreditItem(id: "a", kind: .full, expiresAt: Self.at("2026-12-01 14:20:00")),
            ResetCreditItem(id: "b", kind: .weekly, expiresAt: Self.at("2026-12-09 14:00:00")),
            ResetCreditItem(id: "c", kind: .fable, count: 3, expiresAt: Self.at("2027-03-07 10:00:00")),
            ResetCreditItem(id: "d", kind: .full, expiresAt: nil),
        ], count: 4))
        let rows = line.rows

        #expect(rows.map(\.number) == [1, 2, 3, 4])
        #expect(rows.map(\.kindText) == ["전체 재설정", "주간 재설정", "Fable 재설정 ×3", "전체 재설정"])
        #expect(rows.map(\.expiryText) == ["12월 1일 14:20까지", "12월 9일 14:00까지", "3월 7일 10:00까지", "만료 없음"])
        #expect(rows.map(\.timeLeftText) == ["5시간 20분", "8일 5시간", "3개월 6일", ""])
        #expect(rows.map(\.accessibilityLabel) == [
            "1, 전체 재설정, 12월 1일 14:20까지, 5시간 20분 남음",
            "2, 주간 재설정, 12월 9일 14:00까지, 8일 5시간 남음",
            "3, Fable 재설정 ×3, 3월 7일 10:00까지, 3개월 6일 남음",
            "4, 전체 재설정, 만료 없음",
        ])
    }

    @Test func theTimeLeftDropsAZeroTail() {
        func left(_ expiry: String) -> String {
            PanelResetCreditRow.timeLeft(until: Self.at(expiry), now: Self.nine, timeZone: Self.seoul)
        }
        #expect(left("2026-12-01 14:00:00") == "5시간")
        #expect(left("2026-12-01 09:20:00") == "20분")
        #expect(left("2026-12-09 09:00:00") == "8일")
        #expect(left("2027-03-01 09:00:00") == "3개월")
        #expect(left("2027-01-01 08:59:00") == "30일 23시간")
        #expect(left("2026-12-01 09:00:30") == "곧")
    }

    @Test func theSpecExampleRowReadsAsTheSpecSays() throws {
        let nineOnTheThird = Self.at("2026-12-03 01:00:00")
        var account = PanelModelTests.account([UsageWindow(id: UsageWindow.weeklyID, used: 10)], name: "claude", provider: .claude)
        account.resetCreditList = ResetCreditList(items: [ResetCreditItem(id: "w", kind: .weekly, expiresAt: Self.at("2026-12-11 07:00:00"))])
        let row = try #require(PanelModel(snapshot: Snapshot(accounts: [account]), now: nineOnTheThird, timeZone: Self.seoul).accounts.first?.resetCreditLine?.rows.first)

        #expect(row.accessibilityLabel == "1, 주간 재설정, 12월 11일 07:00까지, 8일 6시간 남음")
    }

    @Test func thePopoverSaysWhileTheListIsReadOrCouldNotBe() throws {
        #expect(try #require(Self.line(nil, count: 2, loading: true)).statusText == "불러오는 중…")
        #expect(try #require(Self.line(nil, count: 2, failed: true)).statusText == "목록을 불러오지 못했어요")
    }
}
