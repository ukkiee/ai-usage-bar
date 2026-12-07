import Foundation
import Testing
@testable import UsageCore

/// An Account screen whose Account left the list goes back to the settings
/// screen, sliding back (spec 4.15 화면 전환, removal line). A "다시 로그인"
/// screen keeps its place while its login runs and goes the same way after.
@Suite struct GoneAccountScreenTests {
    let gone = "/h/.claude-x"
    let kept = "/h/.claude"

    func listing(_ ids: String..., finding: Bool = false) -> Snapshot {
        Snapshot(accounts: ids.map { AccountSnapshot(provider: .claude, home: $0, name: String($0.split(separator: "/").last ?? ""), isDefault: false) }, isFindingAccounts: finding)
    }

    func onAccountScreen(_ id: String) -> PanelNavigation {
        var navigation = PanelNavigation()
        navigation.openSettings()
        navigation.show(.account(id))
        return navigation
    }

    @Test func anAccountScreenGoesBackToSettingsOnceTheListLacksItsAccount() {
        var navigation = onAccountScreen(gone)

        navigation.follow(listing(kept), running: nil)

        #expect(navigation.screen == .settings)
        #expect(navigation.path == [.usage, .settings])
        #expect(!navigation.isForward)
    }

    @Test func anAccountScreenStaysWhileItsAccountIsListed() {
        var navigation = onAccountScreen(gone)

        navigation.follow(listing(kept, gone), running: nil)

        #expect(navigation.screen == .account(gone))
    }

    @Test func nothingGoesWhileTheFirstDiscoveryRuns() {
        var navigation = onAccountScreen(gone)
        let before = navigation

        navigation.follow(listing(finding: true), running: nil)

        #expect(navigation == before)
    }

    @Test func aReloginScreenStaysWhileItsLoginRunsThenGoesBackToSettings() {
        var navigation = onAccountScreen(gone)
        _ = navigation.startLogin(.relogin(gone), running: nil)

        navigation.follow(listing(kept), running: .relogin(gone))
        #expect(navigation.screen == .relogin(gone))

        navigation.loginClosed(.relogin(gone))
        navigation.follow(listing(kept), running: nil)
        #expect(navigation.path == [.usage, .settings])
    }

    @Test func aReloginScreenWithNoLoginRunningGoesAtOnce() {
        var navigation = onAccountScreen(gone)
        _ = navigation.startLogin(.relogin(gone), running: nil)

        navigation.follow(listing(kept), running: nil)

        #expect(navigation.path == [.usage, .settings])
    }

    /// The folder went while the panel was closed and its "다시 로그인" ran:
    /// the reopened panel's way back no longer holds the gone Account screen.
    @Test func aReopenedPanelGoesBackToSettingsAfterTheLoginOfAGoneAccount() {
        var navigation = onAccountScreen(gone)
        _ = navigation.startLogin(.relogin(gone), running: nil)
        navigation.reopen(running: .relogin(gone))

        navigation.follow(listing(kept), running: .relogin(gone))
        #expect(navigation.screen == .relogin(gone))
        navigation.loginClosed(.relogin(gone))

        #expect(navigation.path == [.usage, .settings])
    }
}
