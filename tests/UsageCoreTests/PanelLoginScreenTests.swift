import Foundation
import Testing
@testable import UsageCore

/// A login in progress keeps its screen, with its progress and "Cancel", until it
/// ends, even when its Account leaves the list.
@Suite struct PanelLoginScreenTests {
    let gone = "/h/.claude-x"

    @Test func aReloginInProgressKeepsItsScreenWhenItsAccountLeavesTheList() {
        var navigation = PanelNavigation()
        navigation.openSettings()
        navigation.show(.account(gone))
        _ = navigation.startLogin(.relogin(gone), running: nil)

        navigation.keepAccounts(["/h/.claude"], running: .relogin(gone))

        #expect(navigation.screen == .relogin(gone))
        #expect(navigation.path == [.usage, .settings, .relogin(gone)])
    }

    @Test func aReopenedPanelKeepsTheLoginScreenOfAnAccountNoSearchFinds() {
        var navigation = PanelNavigation()
        navigation.reopen(running: .relogin(gone))

        navigation.keepAccounts([], running: .relogin(gone))

        #expect(navigation.path == [.usage, .relogin(gone)])
    }

    @Test func theLoginScreenGoesOnceNoLoginRunsAndOtherGoneScreensGoAtOnce() {
        var navigation = PanelNavigation()
        navigation.openSettings()
        navigation.show(.account(gone))
        _ = navigation.startLogin(.relogin(gone), running: nil)

        navigation.keepAccounts(["/h/.claude"], running: .relogin("/h/.codex"))
        #expect(navigation.path == [.usage, .settings])
    }
}
