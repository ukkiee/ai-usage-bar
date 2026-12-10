import Foundation
import Testing
@testable import UsageCore

/// The settings screens as a model (spec 4.9, 4.15): the general section's
/// lines, each Account row with its warnings and its Account screen's fields,
/// and the changes the screens write (AC-2 warning, AC-3, AC-4, AC-25, AC-26, AC-27).
@Suite(.timeLimit(.minutes(1))) struct SettingsWindowTests {
    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    static let nine = PanelModelTests.nine
    let machine = FakeMachine()

    func model(_ snapshot: Snapshot, settings: AppSettings = AppSettings(), launchAtLogin: Bool = true) -> SettingsModel {
        SettingsModel(snapshot: snapshot, settings: settings, launchAtLogin: launchAtLogin, version: "0.1.0", homeDirectory: machine.home, now: .now)
    }

    func makeTheMeasuredFour() {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeCodexAccount(".codex")
        machine.makeCodexAccount(".codex-work")
    }

    // MARK: General

    /// No price table line: the table is only downloaded on its own (AC-25).
    @Test func theGeneralSectionSaysLaunchAtLoginRefreshAndVersion() {
        let general = model(Snapshot(), launchAtLogin: false).general
        #expect(general.launchAtLoginTitle == "로그인 시 실행")
        #expect(general.launchAtLogin == false)
        #expect(general.refreshTitle == "새로 고침")
        #expect(general.refreshText == "5분마다")
        #expect(general.versionTitle == "버전")
        #expect(general.versionText == "0.1.0")
        let titles = SettingsModel.sectionTitles
        #expect([titles.accounts, titles.display, titles.general] == ["계정", "표시", "일반"])
    }

    // MARK: Accounts

    @Test func eachRowShowsTheAccountInTheUsersOrderWithItsSwitch() async throws {
        makeTheMeasuredFour()
        try SettingsStore(environment: machine.environment).update {
            $0.accounts[machine.path(".codex")] = AccountSettings(isHidden: true)
        }
        let rows = model(await machine.restore()).accounts

        #expect(rows.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
        #expect(rows.map(\.badge) == [nil, "S", nil, "W"])
        #expect(rows.map(\.isShown) == [true, true, false, true])
        #expect(rows.map(\.provider) == [.claude, .claude, .codex, .codex])
        #expect(rows.map(\.hiddenTag) == [nil, nil, "숨김", nil])
        #expect(rows[1].showSwitchName == "claude-sub 보이기")
        #expect(rows[1].openName == "claude-sub 계정 설정")
        #expect(rows[1].handleName == "claude-sub 순서 바꾸기")
        #expect(rows.map(\.subtitle) == ["~/.claude", "~/.claude-sub", "~/.codex", "~/.codex-work"])
    }

    @Test func aCopyRowCarriesTheCopyWarning() async {
        machine.makeCodexAccount(".codex", refreshToken: "same")
        machine.makeCodexAccount(".codex-backup", refreshToken: "same")
        machine.makeCodexAccount(".codex-work")
        let rows = model(await machine.restore()).accounts

        #expect(rows.map(\.copyWarning) == [
            "다른 계정의 로그인을 복사한 폴더예요. 이 계정은 로그인을 갱신하지 않아요.",
            "다른 계정의 로그인을 복사한 폴더예요. 이 계정은 로그인을 갱신하지 않아요.",
            nil,
        ])
        #expect(rows.map(\.copyTag) == ["사본", "사본", nil])
    }

    @Test func anExpiredLoginRowSaysSo() {
        let fine = PanelModelTests.account([], name: "claude")
        let expired = PanelModelTests.account([], name: "codex-work", provider: .codex, problem: .loginExpired)
        let failed = PanelModelTests.account([], name: "codex", provider: .codex, problem: .connectionFailed)
        #expect(model(Snapshot(accounts: [fine, expired, failed])).accounts.map(\.status) == [nil, "로그인 만료", nil])
    }

    @Test func theAccountScreenHoldsTheNameBadgeAndFolder() async throws {
        makeTheMeasuredFour()
        try SettingsStore(environment: machine.environment).update {
            $0.accounts[machine.path(".claude-sub")] = AccountSettings(name: "work")
        }
        let rows = model(await machine.restore(), settings: SettingsStore(environment: machine.environment).load()).accounts

        #expect(rows[1].info.name == "work")
        #expect(rows[1].info.namePlaceholder == "claude-sub")
        #expect(rows[1].info.badge == "S")
        #expect(rows[1].info.folder == "~/.claude-sub")
        #expect(rows[0].info.name == "")
        #expect(rows[0].info.badge == "")
    }

    @Test func twoAccountsOfOneProviderWearingOneLetterAreWarnedButAllowed() async throws {
        makeTheMeasuredFour()
        machine.makeClaudeAccount(".claude-second")
        try SettingsStore(environment: machine.environment).update {
            $0.accounts[machine.path(".codex"), default: AccountSettings()].badge = "s"
        }
        let rows = model(await machine.restore()).accounts

        #expect(rows.map(\.name) == ["claude", "claude-second", "claude-sub", "codex", "codex-work"])
        #expect(rows.map(\.badge) == [nil, "S", "S", "S", "W"])
        #expect(rows.map(\.info.badgeWarning) == [nil, "같은 서비스에 배지 S인 계정이 또 있어요.", "같은 서비스에 배지 S인 계정이 또 있어요.", nil, nil])
    }

    // MARK: Changes the screens write

    @Test func aNewNameIsSavedAndABlankOneGoesBackToTheFolderName() async throws {
        makeTheMeasuredFour()
        let store = SettingsStore(environment: machine.environment)
        let id = machine.path(".claude-sub")

        try store.update { $0.setName("  work ", for: id) }
        #expect(await machine.restore().accounts[1].name == "work")
        #expect(await machine.restore().accounts[1].badge == "S")

        try store.update { $0.setName("   ", for: id) }
        #expect(store.load().accounts[id]?.name == nil)
        #expect(await machine.restore().accounts[1].name == "claude-sub")
    }

    @Test(arguments: [("q", "Q"), ("", nil), ("  ", nil), ("zed", "Z")] as [(String, String?)])
    func aBadgeTypedOnTheAccountScreenIsSavedAsOneLetterOrNone(typed: String, shown: String?) async throws {
        makeTheMeasuredFour()
        let store = SettingsStore(environment: machine.environment)
        try store.update { $0.setBadge(typed, for: machine.path(".codex-work")) }
        #expect(await machine.restore().accounts[3].badge == shown)
    }

    @Test func theShowSwitchIsSaved() async throws {
        makeTheMeasuredFour()
        let store = SettingsStore(environment: machine.environment)
        try store.update { $0.setShown(false, for: machine.path(".codex")) }
        #expect(await machine.restore().accounts.map(\.isHidden) == [false, false, true, false])
        try store.update { $0.setShown(true, for: machine.path(".codex")) }
        #expect(await machine.restore().accounts.map(\.isHidden) == [false, false, false, false])
    }

    /// Ids of folders that are gone keep their place, so the order holds when
    /// such a folder comes back.
    @Test func aDragMovesTheRowsAndKeepsAGoneFoldersPlace() {
        var settings = AppSettings(order: ["/a", "/gone", "/b", "/c"])
        settings.moveAccounts(["/a", "/b", "/c"], fromOffsets: [2], toOffset: 0)
        #expect(settings.order == ["/c", "/gone", "/a", "/b"])
        settings.moveAccounts(["/c", "/a", "/b"], fromOffsets: [0], toOffset: 3)
        #expect(settings.order == ["/a", "/gone", "/b", "/c"])
    }

    // MARK: Display

    @Test func theDisplaySectionShowsTheSavedSwitches() {
        let display = PanelDisplay(chart: false)
        #expect(model(Snapshot(), settings: AppSettings(display: display)).display == display)
        #expect(SettingsModel.displayNote == "모든 계정에 똑같이 적용돼요.")
    }
}

/// Launch at login (AC-27): on at the first launch, the user's choice after.
@Suite struct LaunchAtLoginTests {
    let machine = FakeMachine()
    var store: SettingsStore { SettingsStore(environment: machine.environment) }

    final class FakeLoginItem: LoginItem, @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = false
        private(set) var calls: [Bool] = []
        var failure: (any Error)?
        var isEnabled: Bool { lock.withLock { enabled } }
        func setEnabled(_ on: Bool) throws {
            try lock.withLock {
                calls.append(on)
                if let failure { throw failure }
                enabled = on
            }
        }
    }

    @Test func theFirstLaunchTurnsItOn() {
        let item = FakeLoginItem()
        LaunchAtLogin.firstLaunch(item: item, store: store)
        #expect(item.isEnabled)
        #expect(item.calls == [true])
        #expect(store.load().launchAtLoginSet)
    }

    @Test func aLaterLaunchLeavesTheUsersChoiceAlone() throws {
        let item = FakeLoginItem()
        LaunchAtLogin.firstLaunch(item: item, store: store)
        try LaunchAtLogin.set(false, item: item, store: store)

        LaunchAtLogin.firstLaunch(item: item, store: store)

        #expect(!item.isEnabled)
        #expect(item.calls == [true, false])
    }

    struct Refused: Error {}

    /// A registration the system refused is tried again at the next launch.
    @Test func aRefusedFirstRegistrationIsTriedAgainNextLaunch() {
        let item = FakeLoginItem()
        item.failure = Refused()
        LaunchAtLogin.firstLaunch(item: item, store: store)
        #expect(!store.load().launchAtLoginSet)
        #expect(machine.log.text.contains("login item"))

        item.failure = nil
        LaunchAtLogin.firstLaunch(item: item, store: store)
        #expect(item.isEnabled)
        #expect(store.load().launchAtLoginSet)
    }

    @Test func turningTheSwitchOffBeforeAnyLaunchStillCountsAsTheUsersChoice() throws {
        let item = FakeLoginItem()
        try LaunchAtLogin.set(false, item: item, store: store)
        LaunchAtLogin.firstLaunch(item: item, store: store)
        #expect(item.calls == [false])
    }
}

extension SettingsWindowTests {
    /// Two Accounts may wear one name; their switch and buttons then say which folder.
    @Test func controlsOfTwoAccountsWithOneNameSayWhichFolder() async throws {
        machine.makeClaudeAccount(".claude-a")
        machine.makeCodexAccount(".codex-b")
        machine.makeClaudeAccount(".claude-sub")
        try SettingsStore(environment: machine.environment).update {
            $0.setName("work", for: machine.path(".claude-a"))
            $0.setName("work", for: machine.path(".codex-b"))
        }

        let rows = model(await machine.restore()).accounts

        #expect(rows.map(\.name) == ["work", "claude-sub", "work"])
        #expect(rows.map(\.showSwitchName) == ["work (~/.claude-a) 보이기", "claude-sub 보이기", "work (~/.codex-b) 보이기"])
        #expect(rows.map(\.handleName) == ["work (~/.claude-a) 순서 바꾸기", "claude-sub 순서 바꾸기", "work (~/.codex-b) 순서 바꾸기"])
        #expect(rows.map(\.openName) == ["work (~/.claude-a) 계정 설정", "claude-sub 계정 설정", "work (~/.codex-b) 계정 설정"])
        #expect(rows.map(\.reloginName) == ["work (~/.claude-a) 다시 로그인", "claude-sub 다시 로그인", "work (~/.codex-b) 다시 로그인"])
    }

    /// "ß" is one letter that capitalises to two: the badge keeps one.
    @Test func aBadgeWhoseCapitalIsTwoLettersKeepsOne() async throws {
        machine.makeCodexAccount("Backups/ß-work")
        machine.makeCodexAccount(".codex-sub")
        try SettingsStore(environment: machine.environment).update { $0.addFolder(machine.path("Backups/ß-work")) }

        let rows = model(await machine.restore()).accounts

        #expect(rows.map(\.name) == ["codex-sub", "ß-work"])
        #expect(rows.map(\.badge) == ["S", "S"])
        #expect(rows.map(\.info.badge) == ["S", "S"])
        #expect(rows.map(\.info.badgeWarning) == ["같은 서비스에 배지 S인 계정이 또 있어요.", "같은 서비스에 배지 S인 계정이 또 있어요."])
    }

    /// Until the first search ends the list is empty because nothing was looked at yet.
    @Test func whileTheFirstSearchRunsTheAccountListSaysNothingIsMissing() {
        let account = AccountSnapshot(provider: .claude, home: "/home/.claude", name: "claude", isDefault: true)

        #expect(SettingsModel.emptyListText(Snapshot(isFindingAccounts: true)) == nil)
        #expect(SettingsModel.emptyListText(Snapshot()) == "계정을 찾지 못했어요.")
        #expect(SettingsModel.emptyListText(Snapshot(accounts: [account])) == nil)
    }
}

extension SettingsWindowTests {
    /// "Straße" and "STRASSE" are one name to a case-blind reader: each control
    /// says its folder, in the settings screens and on the panel's warning alike.
    @Test func namesThatMatchIgnoringCaseSayWhichFolder() {
        let accounts = [
            AccountSnapshot(provider: .claude, home: "/home/.claude-a", name: "Straße", isDefault: false, problem: .loginExpired),
            AccountSnapshot(provider: .codex, home: "/home/.codex-b", name: "STRASSE", isDefault: false, problem: .loginExpired),
            AccountSnapshot(provider: .claude, home: "/home/.claude-sub", name: "Strasser", isDefault: false, problem: .loginExpired),
        ]

        let rows = model(Snapshot(accounts: accounts)).accounts
        let panel = PanelModel(snapshot: Snapshot(accounts: accounts), now: PanelModelTests.nine, timeZone: PanelModelTests.seoul)

        #expect(rows.map(\.showSwitchName) == ["Straße (/home/.claude-a) 보이기", "STRASSE (/home/.codex-b) 보이기", "Strasser 보이기"])
        #expect(rows.map(\.handleName) == ["Straße (/home/.claude-a) 순서 바꾸기", "STRASSE (/home/.codex-b) 순서 바꾸기", "Strasser 순서 바꾸기"])
        #expect(rows.map(\.reloginName) == ["Straße (/home/.claude-a) 다시 로그인", "STRASSE (/home/.codex-b) 다시 로그인", "Strasser 다시 로그인"])
        #expect(panel.accounts.map { $0.warning?.reloginName } == ["Straße (/home/.claude-a) 다시 로그인", "STRASSE (/home/.codex-b) 다시 로그인", "Strasser 다시 로그인"])
    }
}
