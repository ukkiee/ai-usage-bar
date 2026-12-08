import Foundation
import Testing
@testable import UsageCore

/// "이전 로그인을 정리하는 중…" stays on the screen whose press started that
/// sign-out (app-login spec 4.8): a press the name screen let go reaches no
/// later form, and a later press takes the screen from an earlier one. The
/// forms here stand in for the flow's, in the order the flow hands them over.
/// Not covered: that `AddAccountFlow` (app target, no tests) lets the press go
/// on every way off its form; that is read from its code.
@Suite(.timeLimit(.minutes(1))) struct LeftoverClearingScreenTests {
    func form(_ name: String) -> NewAccountForm {
        var form = NewAccountForm(provider: .claude)
        form.edit(provider: .claude, name: name, accounts: [])
        return form
    }

    @Test func aPressShowsClearingThenWhatTheSheetShowedBefore() {
        var screen = LeftoverClearingScreen()
        var shown = form("2")
        shown.loginFailed("이전 로그인을 지우지 못했어요")
        let press = screen.begin()
        screen.started(press, on: &shown)
        #expect(shown.sheet.phase == .clearingLeftoverLogin)
        screen.ended(press, on: &shown)
        #expect(shown.sheet.phase == .failed("이전 로그인을 지우지 못했어요"))
    }

    @Test func aPressLetGoBeforeItsSignOutStartsLeavesTheNextFormAsItWas() {
        var screen = LeftoverClearingScreen()
        let press = screen.begin()
        // The name screen is left while the Keychain is still asked, and a
        // new form of the same name opens.
        screen.letGo()
        var next = form("2")
        screen.started(press, on: &next)
        #expect(next.sheet.phase == .editing)
        screen.ended(press, on: &next)
        #expect(next.sheet.phase == .editing)
    }

    @Test func aPressLetGoAfterItsSignOutStartedLeavesTheNextFormAsItWas() {
        var screen = LeftoverClearingScreen()
        var first = form("2")
        let press = screen.begin()
        screen.started(press, on: &first)
        screen.letGo()
        var next = form("2")
        next.loginFailed("로그인하지 못했어요")
        screen.ended(press, on: &next)
        #expect(next.sheet.phase == .failed("로그인하지 못했어요"))
    }

    @Test func aLaterPressTakesTheScreenFromAnEarlierOne() {
        var screen = LeftoverClearingScreen()
        var shown = form("2")
        let earlier = screen.begin()
        let later = screen.begin()
        screen.started(earlier, on: &shown)
        #expect(shown.sheet.phase == .editing)
        screen.started(later, on: &shown)
        #expect(shown.sheet.phase == .clearingLeftoverLogin)
        // The earlier press ending does not end the later one's sign-out on the sheet.
        screen.ended(earlier, on: &shown)
        #expect(shown.sheet.phase == .clearingLeftoverLogin)
        screen.ended(later, on: &shown)
        #expect(shown.sheet.phase == .editing)
    }
}
