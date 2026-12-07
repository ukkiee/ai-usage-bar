import Foundation
import Testing
@testable import UsageCore

/// Which screen the Usage Panel opens on and how its screens move (spec 4.15,
/// AC-37): every opening starts on the usage screen unless a login the
/// screens started still runs.
@Suite struct PanelNavigationTests {
    func walked(_ screens: PanelScreen...) -> PanelNavigation {
        var navigation = PanelNavigation()
        navigation.openSettings()
        for screen in screens { navigation.show(screen) }
        return navigation
    }

    @Test func aFreshPanelShowsTheUsageScreenWithNoWayBack() {
        let navigation = PanelNavigation()
        #expect(navigation.screen == .usage)
        #expect(!navigation.canGoBack)
    }

    @Test(arguments: [
        [PanelScreen.settings],
        [.settings, .account("/h/.claude")],
        [.settings, .addAccount],
        [.relogin("/h/.codex")],
    ])
    func reopeningWithNoLoginRunningGoesBackToTheUsageScreen(walk: [PanelScreen]) {
        var navigation = PanelNavigation()
        for screen in walk { navigation.show(screen) }
        #expect(navigation.screen == walk.last)

        navigation.reopen(running: nil)

        #expect(navigation.path == [.usage])
        #expect(navigation.isForward)
    }

    @Test func reopeningWhileANewAccountLogsInShowsItsScreenWithTheWayBackThroughSettings() {
        var navigation = walked(.addAccount)
        navigation.back()
        navigation.back()
        #expect(navigation.screen == .usage)

        navigation.reopen(running: .newAccount)

        #expect(navigation.path == [.usage, .settings, .newAccountLogin])
        #expect(navigation.screen.isLogin)
    }

    @Test func reopeningWhileAnAccountLogsInAgainShowsThatAccountsLoginScreen() {
        var navigation = PanelNavigation()
        navigation.reopen(running: .relogin("/h/.codex-work"))
        #expect(navigation.screen == .relogin("/h/.codex-work"))
        navigation.back()
        #expect(navigation.screen == .usage)
    }

    @Test func theGearOpensTheSettingsScreenFromAnywhere() {
        var navigation = PanelNavigation()
        navigation.openSettings()
        #expect(navigation.path == [.usage, .settings])
        #expect(navigation.isForward)

        navigation = walked(.account("/h/.claude"))
        navigation.openSettings()
        #expect(navigation.path == [.usage, .settings])
        #expect(!navigation.isForward)
    }

    @Test func backSlidesOutToTheRightAndStopsAtTheUsageScreen() {
        var navigation = walked(.account("/h/.claude"))
        #expect(navigation.isForward)
        navigation.back()
        #expect(navigation.screen == .settings)
        #expect(!navigation.isForward)
        navigation.back()
        navigation.back()
        #expect(navigation.path == [.usage])
    }

    /// The app runs one login at a time: asking for another shows the one running.
    @Test func aSecondLoginShowsTheOneRunningAndStartsNothing() {
        var navigation = walked()
        let starts = navigation.openAddAccount(running: nil)
        #expect(starts)
        #expect(navigation.screen == .addAccount)

        navigation = walked(.account("/h/.claude"))
        let startsAnother = navigation.startLogin(.relogin("/h/.claude"), running: .newAccount)
        #expect(!startsAnother)
        #expect(navigation.screen == .newAccountLogin)

        navigation = walked()
        let freshWhileRunning = navigation.openAddAccount(running: .relogin("/h/.codex"))
        #expect(!freshWhileRunning)
        #expect(navigation.screen == .relogin("/h/.codex"))
    }

    /// 계정 추가: the service, then the name, then the login once it starts;
    /// when it is done or dropped the settings screen is back with the new
    /// Account, and an opening meanwhile shows the login screen.
    @Test func addingAnAccountGoesServiceThenNameThenLoginThenSettings() {
        var navigation = walked()
        let fresh = navigation.openAddAccount(running: nil)
        #expect(fresh)
        #expect(navigation.screen == .addAccount)
        navigation.show(.newAccountName(.claude))
        #expect(navigation.screen == .newAccountName(.claude))
        #expect(!navigation.screen.isLogin)

        navigation.loginStarted(.newAccount)
        #expect(navigation.path == [.usage, .settings, .addAccount, .newAccountName(.claude), .newAccountLogin])
        #expect(navigation.screen.isLogin)

        var reopened = navigation
        reopened.reopen(running: .newAccount)
        #expect(reopened.screen == .newAccountLogin)

        navigation.loginClosed(.newAccount)
        #expect(navigation.path == [.usage, .settings])
        #expect(!navigation.isForward)
    }

    @Test func aLoginThatEndsTakesItsScreenAwayAndLeavesOthersAlone() {
        var navigation = walked(.addAccount)
        navigation.loginClosed(.newAccount)
        #expect(navigation.path == [.usage, .settings])

        navigation = walked(.relogin("/h/.codex"))
        navigation.loginStarted(.relogin("/h/.codex"))
        #expect(navigation.path == [.usage, .settings, .relogin("/h/.codex")])
        navigation.loginClosed(.relogin("/h/.codex"))
        #expect(navigation.path == [.usage, .settings])

        navigation = walked(.account("/h/.claude"))
        navigation.loginClosed(.newAccount)
        #expect(navigation.path == [.usage, .settings, .account("/h/.claude")])
    }

    /// The X goes back to where the login began, however its screen was
    /// reached since (spec 4.10): settings for a new Account.
    @Test func aNewAccountsLoginReachedFromAnotherScreenGoesBackToSettings() {
        var navigation = walked(.addAccount, .newAccountName(.claude))
        navigation.loginStarted(.newAccount)
        navigation.openSettings()
        navigation.show(.account("/h/.claude"))
        let starts = navigation.startLogin(.relogin("/h/.claude"), running: .newAccount)
        #expect(!starts)
        #expect(navigation.screen == .newAccountLogin)

        navigation.loginClosed(.newAccount)

        #expect(navigation.path == [.usage, .settings])
        #expect(!navigation.isForward)
    }

    /// "다시 로그인" goes back to the screen it was pressed on, after the panel
    /// was closed and opened, or its screen reached another way.
    @Test func aReloginGoesBackToWhereItWasPressed() {
        var navigation = walked(.account("/h/.claude"))
        _ = navigation.startLogin(.relogin("/h/.claude"), running: nil)
        navigation.reopen(running: .relogin("/h/.claude"))
        #expect(navigation.screen == .relogin("/h/.claude"))
        navigation.loginClosed(.relogin("/h/.claude"))
        #expect(navigation.path == [.usage, .settings, .account("/h/.claude")])

        navigation = PanelNavigation()
        _ = navigation.startLogin(.relogin("/h/.claude"), running: nil)
        navigation.openSettings()
        navigation.show(.account("/h/.claude"))
        _ = navigation.startLogin(.relogin("/h/.claude"), running: .relogin("/h/.claude"))
        navigation.loginClosed(.relogin("/h/.claude"))
        #expect(navigation.path == [.usage])
    }

    @Test func anAccountScreenWhoseAccountLeftTheListGoesBack() {
        var navigation = walked(.account("/h/.claude-x"))
        navigation.keepAccounts(["/h/.claude"], running: nil)
        #expect(navigation.path == [.usage, .settings])

        navigation = walked(.account("/h/.claude"))
        navigation.keepAccounts(["/h/.claude"], running: nil)
        #expect(navigation.screen == .account("/h/.claude"))
    }
}
