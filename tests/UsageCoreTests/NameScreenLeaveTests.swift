import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// Ways off the name screen end its typed form in one place
/// (`PanelNavigation.leavesNameInput`, `NewAccountForm.leave`): a press still
/// waiting makes nothing and starts no CLI, and the folders the form's tries
/// made are judged once. A login already started goes on.
@Suite(.serialized, .timeLimit(.minutes(1))) struct NameScreenLeaveTests {
    enum Way: String, CaseIterable, Sendable { case back, settingsShortcut, panelClosed, relogin, serviceList }

    static func onNameScreen() -> PanelNavigation {
        var navigation = PanelNavigation()
        navigation.openSettings()
        navigation.show(.addAccount)
        navigation.show(.newAccountName(.claude))
        return navigation
    }

    static func leaving(_ way: Way, _ old: PanelNavigation, running: PanelLogin?) -> PanelNavigation {
        var next = old
        switch way {
        case .back: next.back()
        case .settingsShortcut: next.openSettings()
        case .panelClosed: return old.closed(running: running)
        case .relogin: _ = next.startLogin(.relogin("a"), running: running)
        case .serviceList: _ = next.openAddAccount(running: running)
        }
        return next
    }

    struct LinkFailure: AccountFolderMaker {
        func createDirectory(atPath path: String) throws { try LocalAccountFolderMaker().createDirectory(atPath: path) }
        func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws { throw CocoaError(.fileWriteNoPermission) }
    }

    @Test(arguments: Way.allCases)
    func everyWayOffTheNameScreenStartsNoCLIAndJudgesItsFolderOnce(way: Way) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".claude/settings.json")
        var form = NewAccountForm(provider: .claude)
        // A try that made its folder but not its link leaves the folder unclaimed.
        let first = form.edit(provider: .claude, name: "left", accounts: [])
        let sheet = await fixture.creation.sheet(provider: .claude, name: "left", accounts: [])
        let accepted = form.accept(sheet, for: first)
        try #require(accepted)
        #expect(throws: (any Error).self) {
            _ = try form.startLogin(after: sheet, for: first, accounts: [], creation: fixture.creation,
                                    maker: NewAccountFolder(creation: fixture.creation, maker: LinkFailure()))
        }
        try #require(form.unclaimed.count == 1)
        // The next press waits for an earlier flow of the folder.
        let again = form.edit(provider: .claude, name: "left", accounts: [])
        let checked = await fixture.creation.sheet(provider: .claude, name: "left", accounts: [])
        let acceptedAgain = form.accept(checked, for: again)
        try #require(acceptedAgain)
        let press = try #require(form.submission)
        form.waitForEarlierFlow(press)

        let old = Self.onNameScreen()
        let next = Self.leaving(way, old, running: nil)
        #expect(PanelNavigation.leavesNameInput(from: old, to: next, running: nil))
        let judged = form.leave()
        #expect(form.leave().isEmpty)

        // The wait ends and the press goes on: nothing is made, no CLI starts.
        form.endWait()
        let fresh = await fixture.creation.sheet(provider: .claude, name: "left", accounts: [])
        let flow = NewAccountFolder(creation: fixture.creation, maker: fixture.maker)
        let plan = try form.startLogin(after: fresh, for: press, accounts: [], creation: fixture.creation, maker: flow)
        #expect(plan == nil)
        #expect(form.submission == nil)
        #expect(fixture.maker.log.isEmpty)
        #expect(fixture.terminal.requests.isEmpty)

        #expect(judged.count == 1)
        for folder in judged {
            _ = await NewAccountFolder.endWithoutLogin(folder, creation: fixture.creation, maker: fixture.maker, accounts: { [] })
        }
        #expect(fixture.maker.trashed.count == 1)
    }

    @Test(arguments: Way.allCases)
    func aLoginAlreadyStartedGoesOnWhicheverWayTheScreenIsLeft(way: Way) {
        var old = Self.onNameScreen()
        old.loginStarted(.newAccount)
        #expect(!PanelNavigation.leavesNameInput(from: old, to: Self.leaving(way, old, running: .newAccount), running: .newAccount))
    }

    @Test func theLoginScreenComingUpIsNoWayOff() {
        let old = Self.onNameScreen()
        var next = old
        next.loginStarted(.newAccount)
        #expect(!PanelNavigation.leavesNameInput(from: old, to: next, running: nil))
    }
}

/// A form whose screens came back as the login screen alone (the panel was
/// reopened while its login ran) is still the form: after the run failed, a
/// retry press still checking ends with any way off, and starts no CLI. A
/// login already running goes on.
@Suite(.serialized, .timeLimit(.minutes(1))) struct ReopenedFormLeaveTests {
    typealias Way = NameScreenLeaveTests.Way

    /// The panel closed while the new Account's login ran, and opened again.
    static func reopenedLoginScreen() -> PanelNavigation {
        var navigation = NameScreenLeaveTests.onNameScreen()
        navigation.reopen(running: .newAccount)
        return navigation
    }

    @Test(arguments: Way.allCases)
    func aRetryAfterTheScreensCameBackStartsNoCLIOnceLeft(way: Way) async throws {
        let fixture = NewAccountFolderCleanupTests()
        var form = NewAccountForm(provider: .codex)
        let first = form.edit(provider: .codex, name: "again", accounts: [])
        let accepted = form.accept(await fixture.creation.sheet(provider: .codex, name: "again", accounts: []), for: first)
        try #require(accepted)
        form.setPhase(.running)
        // The run failed: the form is checked again and the retry is pressed.
        form.loginFailed("로그인하지 못했어요")
        let retry = form.edit(provider: .codex, name: "again", accounts: [])
        let checked = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [], phase: form.sheet.phase)
        let acceptedAgain = form.accept(checked, for: retry)
        try #require(acceptedAgain)
        let press = try #require(form.submission)

        let old = Self.reopenedLoginScreen()
        try #require(old.path == [.usage, .settings, .newAccountLogin])
        let next = NameScreenLeaveTests.leaving(way, old, running: nil)
        let leaves = PanelNavigation.leavesNameInput(from: old, to: next, running: nil)
        #expect(leaves)
        if leaves { _ = form.leave() }

        // The press's check answers after the way off.
        let fresh = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        let plan = try form.startLogin(after: fresh, for: press, accounts: [], creation: fixture.creation, maker: fixture.maker)
        #expect(plan == nil)
        #expect(fixture.maker.log.isEmpty)
        #expect(fixture.terminal.requests.isEmpty)
    }

    @Test(arguments: Way.allCases)
    func aLoginRunningOnTheReopenedScreenGoesOn(way: Way) {
        let old = Self.reopenedLoginScreen()
        #expect(!PanelNavigation.leavesNameInput(from: old, to: NameScreenLeaveTests.leaving(way, old, running: .newAccount), running: .newAccount))
    }

    /// ‹ from the login screen to the name screen keeps the form.
    @Test func backFromTheLoginScreenToItsNameScreenKeepsTheForm() {
        var old = NameScreenLeaveTests.onNameScreen()
        old.show(.newAccountLogin)
        var next = old
        next.back()
        #expect(!PanelNavigation.leavesNameInput(from: old, to: next, running: nil))
    }
}
