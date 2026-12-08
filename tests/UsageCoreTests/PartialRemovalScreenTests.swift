import Foundation
import Testing
@testable import UsageCore

/// A removal that signed the Account out but could not move its folder to
/// the Trash forgets the Account, so the next discovery no longer lists it;
/// the screen its card was started from, still shown with that card, stays
/// until the user closes the card ("확인", Return, Esc), which goes back to
/// the settings screen. Any other screen of that Account, such as one opened
/// again while the removal ran, has no card and goes with the list, so its
/// fields cannot write the forgotten Account's settings back. A closed panel
/// keeps nothing (app-login spec 4.5, 4.12-7, AC-5). Every other ending
/// leaves the screens to the list as before (spec 4.15 removal line).
///
/// Not covered: the app target's wiring, that `PanelController` reports the
/// card's "제거" and "로그아웃 없이 제거" through `removalStarted`, that
/// `AppDelegate` hands the result over before it forgets the Account and that
/// the card's "확인", Return and Esc reach `closeRemovalEnding`; render-states
/// checks the keys on the card.
@Suite struct PartialRemovalScreenTests {
    let gone = "/h/.claude-x"
    let kept = "/h/.claude"
    let other = "/h/.claude-y"

    func listing(_ ids: String...) -> Snapshot {
        Snapshot(accounts: ids.map { AccountSnapshot(provider: .claude, home: $0, name: String($0.split(separator: "/").last ?? ""), isDefault: false) }, isFindingAccounts: false)
    }

    func onAccountScreen(_ id: String) -> PanelNavigation {
        var navigation = PanelNavigation()
        navigation.openSettings()
        navigation.show(.account(id))
        return navigation
    }

    func held(_ id: String) -> PanelNavigation {
        var navigation = onAccountScreen(id)
        navigation.removalStarted(id)
        navigation.removalEnded(id, .signedOutNotMoved, panelOpen: true)
        return navigation
    }

    /// The way RR2-1 found: the card's screen left while its removal runs
    /// (⌘, or the panel closed and opened again), then the same Account's
    /// screen opened afresh. That screen has no card, so the discovery
    /// without the Account takes it, as for every other ending.
    @Test func aScreenOpenedAgainDuringTheRemovalIsNotHeld() {
        let ways: [(String, (inout PanelNavigation) -> Void)] = [
            ("⌘,", { $0.openSettings() }),
            ("panel opened again", { $0.reopen(running: nil); $0.openSettings() }),
            ("‹", { $0.back() }),
        ]
        for (way, leave) in ways {
            var navigation = onAccountScreen(gone)
            navigation.removalStarted(gone)
            leave(&navigation)
            navigation.show(.account(gone))

            navigation.removalEnded(gone, .signedOutNotMoved, panelOpen: true)
            navigation.follow(listing(kept), running: nil)

            #expect(navigation.heldRemoval == nil, "\(way)")
            #expect(navigation.path == [.usage, .settings], "\(way)")
        }
    }

    /// A login screen that comes up over the held screen (a new Account's
    /// CLI starting) takes its card; ‹ from the login must not find the
    /// screen again without it.
    @Test func aLoginScreenOverTheHeldScreenLetsItGo() {
        var navigation = held(gone)
        navigation.loginStarted(.newAccount)
        #expect(navigation.heldRemoval == nil)

        navigation.follow(listing(kept), running: .newAccount)
        navigation.back()

        #expect(navigation.path == [.usage, .settings])
    }

    /// A removal started on another screen has no card here, even when it
    /// is the same Account's.
    @Test func onlyTheScreenARemovalStartedOnCanHoldIt() {
        var elsewhere = PanelNavigation()
        elsewhere.openSettings()
        elsewhere.removalStarted(gone)
        elsewhere.show(.account(gone))
        elsewhere.removalEnded(gone, .signedOutNotMoved, panelOpen: true)
        #expect(elsewhere.heldRemoval == nil)
    }

    @Test func onlyAForgottenAccountWithALineToShowHoldsItsScreen() {
        let endings: [(RemovalResult, Bool)] = [
            (.removed, false),
            (.signedOutNotMoved, true),
            (.signOutFailed(.exitCode(1)), false),
            (.signOutFailed(.timedOut), false),
            (.trashFailed, false),
            (.saveFailed, false),
            (.notRemovable, false),
            (.loggingIn, false),
        ]
        for (result, holds) in endings {
            #expect(result.holdsAccountScreen == holds, "\(result)")
        }
    }

    @Test func theHeldScreenOutlastsEveryDiscoveryWithoutItsAccount() {
        var navigation = held(gone)

        navigation.follow(listing(kept), running: nil)
        navigation.follow(listing(kept, other), running: nil)
        navigation.keepAccounts([kept], running: nil)

        #expect(navigation.path == [.usage, .settings, .account(gone)])
        #expect(navigation.heldRemoval == gone)
    }

    @Test func closingTheCardGoesBackToSettingsWithoutTheAccount() {
        var navigation = held(gone)
        navigation.follow(listing(kept), running: nil)

        navigation.closeRemovalEnding(gone)
        navigation.follow(listing(kept), running: nil)

        #expect(navigation.path == [.usage, .settings])
        #expect(!navigation.isForward)
        #expect(navigation.heldRemoval == nil)
    }

    /// ‹ and ⌘, leave the screen too; none of them leaves the hold behind for
    /// an Account of the same folder found again later.
    @Test func everyWayOffTheScreenLetsItGo() {
        let ways: [(String, (inout PanelNavigation) -> Void)] = [
            ("확인", { $0.closeRemovalEnding(gone) }),
            ("‹", { $0.back() }),
            ("⌘,", { $0.openSettings() }),
        ]
        for (way, leave) in ways {
            var navigation = held(gone)
            leave(&navigation)
            #expect(navigation.path == [.usage, .settings], "\(way)")
            #expect(navigation.heldRemoval == nil, "\(way)")

            navigation.follow(listing(kept, gone), running: nil)
            navigation.show(.account(gone))
            navigation.follow(listing(kept), running: nil)
            #expect(navigation.path == [.usage, .settings], "\(way): found again, then gone")
        }
    }

    @Test func aClosedPanelKeepsNothing() {
        var navigation = held(gone)
        #expect(navigation.closed(running: nil).path == [.usage])
        #expect(navigation.closed(running: nil).heldRemoval == nil)

        navigation.reopen(running: nil)
        #expect(navigation.heldRemoval == nil)

        var ended = onAccountScreen(gone)
        ended.removalStarted(gone)
        ended.removalEnded(gone, .signedOutNotMoved, panelOpen: false)
        ended.follow(listing(kept), running: nil)
        #expect(ended.path == [.usage, .settings])
    }

    /// A reopening onto a login's screen keeps the way back the login came
    /// by; the held Account screen is not part of it once the panel closed.
    @Test func aPanelOpenedOnALoginDropsTheHeldScreen() {
        var navigation = held(gone)
        _ = navigation.startLogin(.newAccount, running: nil)
        navigation.reopen(running: .newAccount)

        navigation.follow(listing(kept), running: .newAccount)

        #expect(!navigation.path.contains(.account(gone)))
        #expect(navigation.heldRemoval == nil)
    }

    @Test func everyOtherEndingLeavesTheScreenToTheList() {
        for result in [RemovalResult.removed, .signOutFailed(.exitCode(1)), .trashFailed, .saveFailed, .notRemovable, .loggingIn] {
            var navigation = onAccountScreen(gone)
            navigation.removalStarted(gone)
            navigation.removalEnded(gone, result, panelOpen: true)
            #expect(navigation.heldRemoval == nil, "\(result)")
            #expect(navigation.removalOnScreen == nil, "\(result)")

            navigation.follow(listing(kept, gone), running: nil)
            #expect(navigation.screen == .account(gone), "\(result): still listed")
            navigation.follow(listing(kept), running: nil)
            #expect(navigation.path == [.usage, .settings], "\(result): gone")
        }
    }

    /// The card is up on the screen shown; a removal that ends elsewhere has
    /// no card in sight.
    @Test func onlyTheScreenShownIsHeld() {
        var moved = onAccountScreen(gone)
        moved.removalStarted(gone)
        moved.back()
        moved.removalEnded(gone, .signedOutNotMoved, panelOpen: true)
        #expect(moved.heldRemoval == nil)

        var navigation = held(gone)
        navigation.removalEnded(other, .signedOutNotMoved, panelOpen: true)
        navigation.removalEnded(other, .removed, panelOpen: true)
        navigation.follow(listing(kept), running: nil)
        #expect(navigation.heldRemoval == gone)
        #expect(navigation.screen == .account(gone))

        navigation.closeRemovalEnding(other)
        #expect(navigation.screen == .account(gone))
    }
}
