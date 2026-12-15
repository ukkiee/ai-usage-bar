import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// Ways off the name screen end its typed form in one place
/// (`PanelNavigation.leavesNameInput`, `NewAccountForm.leave`): a press still
/// waiting makes nothing and starts no CLI, and the folders the form's tries
/// made are judged once. A login already started goes on (spec 4.10, 4.15).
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

/// A run's success is told only for a CLI that exited 0 with a login read
/// from the folder, a switch on its last output too (spec 4.10, AC-43).
@Suite(.serialized, .timeLimit(.minutes(1))) struct RunOutcomeTests {
    /// Exits with `status` on its last output, and holds that output until the
    /// test has cancelled the run (a switch).
    final class FinalOutputTerminal: TerminalLauncher, TerminalSession, TerminalExitStatus, Sendable {
        let finished: Box<Bool>
        let drained: Box<Bool>
        let status: Int32?
        let atExit: @Sendable () -> Void

        init(finished: Box<Bool>, drained: Box<Bool>, status: Int32?, atExit: @escaping @Sendable () -> Void) {
            self.finished = finished
            self.drained = drained
            self.status = status
            self.atExit = atExit
        }

        func start(_ request: TerminalRequest) throws -> any TerminalSession { self }
        func read(waiting seconds: Double) async -> TerminalRead {
            if finished.value == true { return .exited }
            atExit()
            finished.set(true)
            while drained.value != true { await Task.yield() }
            return .output(Data("complete".utf8))
        }
        func exitStatus(within seconds: Double) async -> Int32? { finished.value == true ? status : nil }
        func stop(grace: Double) async -> Bool { true }
        func write(_ data: Data) async {}
    }

    /// The first run's CLI exits with `status` after writing a login, and a
    /// switch cancels it on its last output; then the switch's run.
    func switchOnTheLastOutput(status: Int32?) async throws -> (first: NewAccountFolder.Step, next: NewAccountFolder.Step, starts: Int) {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.codex, "last-output")
        let finished = Box<Bool>()
        let drained = Box<Bool>()
        let terminal = FinalOutputTerminal(finished: finished, drained: drained, status: status) {
            fixture.machine.makeCodexAccount(".codex-last-output")
        }
        var environment = fixture.environment
        environment.terminals = terminal
        let cli = CLILogin(environment: environment)
        let first = tried.beginRun()
        let task = Task { await tried.run(first, cli: cli, accounts: { [] }) }
        try await fixture.machine.waitUntil("the CLI exited with one final output block") { finished.value == true }
        let second = try #require(tried.switchRun())
        task.cancel()
        drained.set(true)
        let firstStep = await task.value
        // The switch's run: a second start of the fake CLI would read .exited at once.
        let nextStep = await tried.run(second, cli: cli, method: .deviceCode, accounts: { [] })
        return (firstStep, nextStep, 0)
    }

    @Test func aSwitchOnTheLastOutputOfASuccessfulRunTellsTheLoginOnce() async throws {
        let (first, next, _) = try await switchOnTheLastOutput(status: 0)
        #expect(first == .loggedIn)
        #expect(next == .continues)
    }

    /// Exit code 1, and a signal (no exit code), tell no login however the folder looks.
    @Test(arguments: [Int32(1), nil] as [Int32?])
    func aSwitchOnTheLastOutputOfAFailedRunTellsNoLogin(status: Int32?) async throws {
        let (first, next, _) = try await switchOnTheLastOutput(status: status)
        #expect(first != .loggedIn)
        #expect(next != .loggedIn)
    }

    static let credential = #"{"claudeAiOauth":{"accessToken":"token","expiresAt":4102444800000}}"#

    @Test(arguments: [KeychainRead.failed("offline"), .blocked, .found(credential)])
    func onlyACredentialReadConfirmsANewClaudeLogin(read: KeychainRead) async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.claude, "store")
        let service = ClaudeKeychainService.name(home: tried.path, homeDirectory: fixture.machine.home)
        fixture.terminal.login = { _ in fixture.machine.keychain.items[service] = read }
        let step = await tried.run(tried.beginRun(), cli: CLILogin(environment: fixture.environment), accounts: { [] })
        #expect(fixture.terminal.requests.count == 1)
        #expect((step == .loggedIn) == (read == .found(Self.credential)))
    }

    /// "다시 로그인" judges its run the same way: a Keychain that could not be
    /// read is no login, and the Account's removal record stays.
    @Test(arguments: [KeychainRead.failed("offline"), .blocked, .found(credential)])
    func onlyACredentialReadConfirmsALoginAgain(read: KeychainRead) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder(".claude-again")
        let home = fixture.machine.home + "/.claude-again"
        let service = ClaudeKeychainService.name(home: home, homeDirectory: fixture.machine.home)
        fixture.terminal.login = { _ in fixture.machine.keychain.items[service] = read }
        let outcome = await CLILogin(environment: fixture.environment).run(.claude, home: home)
        #expect(fixture.terminal.requests.count == 1)
        #expect((outcome == .loggedIn) == (read == .found(Self.credential)))
    }

    @Test func anUnavailableStoreDoesNotConfirmAClaudeLogin() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.claude, "unavailable")
        let service = ClaudeKeychainService.name(home: tried.path, homeDirectory: fixture.machine.home)
        fixture.terminal.login = { _ in fixture.machine.keychain.items[service] = .failed("offline") }
        let step = await tried.run(tried.beginRun(), cli: CLILogin(environment: fixture.environment), accounts: { [] })
        #expect(fixture.terminal.requests.count == 1)
        #expect(!fixture.exists(tried.path + "/.credentials.json"))
        #expect(step != .loggedIn)
    }
}

/// An existing folder reached through a link may be logged in under its real
/// path's Keychain name: no new CLI starts in it (spec 4.10, AC-28).
@Suite(.serialized, .timeLimit(.minutes(1))) struct AliasKeychainTests {
    /// The folder's real path, as Foundation spells it.
    static func realName(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    @Test(arguments: [true, false])
    func thePlanRefusesAnAliasLoggedInUnderItsRealName(loggedIn: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder("real-claude")
        fixture.machine.link(".claude-alias", to: fixture.machine.home + "/real-claude")
        if loggedIn {
            let service = ClaudeKeychainService.name(home: Self.realName(fixture.machine.home + "/real-claude"), homeDirectory: fixture.machine.home)
            fixture.machine.keychain.items[service] = .found("{}")
        }
        let plan = await fixture.creation.plan(provider: .claude, name: "alias", accounts: [])
        if loggedIn {
            #expect(plan == .failure(AccountCreation.Refusal(message: AddAccountSheet.alreadyLoggedIn)))
        } else {
            #expect((try? plan.get())?.createsFolder == false)
        }
    }

    @Test(arguments: [true, false])
    func noCLIStartsInAnAliasLoggedInUnderItsRealName(loggedIn: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder("real-claude")
        fixture.machine.link(".claude-alias", to: fixture.machine.home + "/real-claude")
        let tried = try await fixture.press(.claude, "alias")
        if loggedIn {
            // Logged in under the real name after the plan, before the start.
            let service = ClaudeKeychainService.name(home: Self.realName(fixture.machine.home + "/real-claude"), homeDirectory: fixture.machine.home)
            fixture.machine.keychain.items[service] = .found("{}")
        }
        fixture.terminal.exitCode = 1
        _ = await tried.run(tried.beginRun(), cli: CLILogin(environment: fixture.environment), accounts: { [] })
        #expect(fixture.terminal.requests.count == (loggedIn ? 0 : 1))
    }
}

/// The flow's end asks the Keychain name by name, and a folder gone meanwhile
/// is asked about no more (spec 4.14).
@Suite(.serialized, .timeLimit(.minutes(1))) struct KeychainNamesRecheckTests {
    /// Moves the folder away as the first name is answered.
    final class MovingKeychain: KeychainReader, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        let move: @Sendable () -> Void

        init(move: @escaping @Sendable () -> Void) { self.move = move }

        var servicesRead: [String] { lock.withLock { asked } }

        func readGenericPassword(service: String) async -> KeychainRead {
            let first = lock.withLock { () -> Bool in
                asked.append(service)
                return asked.count == 1
            }
            if first { move() }
            return .notFound
        }
    }

    @Test func aFolderGoneWhileTheKeychainAnswersIsAskedNoMore() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let home = fixture.machine.home
        let plan = try await fixture.creation.plan(provider: .claude, name: "moving", accounts: []).get()
        let tried = try TriedFolder.make(plan, creation: fixture.creation, maker: fixture.maker)
        // A second name for the same folder.
        fixture.machine.link(".claude-moving-link", to: tried.path)
        let keychain = MovingKeychain {
            try? FileManager.default.moveItem(atPath: home + "/.claude-moving", toPath: home + "/moved-away")
        }
        var environment = fixture.environment
        environment.keychain = keychain
        let flow = NewAccountFolder(creation: AccountCreation(environment: environment), maker: fixture.maker)
        let made = try #require(tried.folder.madeFolder)
        flow.takeOn(made)
        let run = try #require(flow.beginRun())
        let step = await flow.runEnded(run, CLILogin.Ended(outcome: .failed("x"), exitStatus: 1), provider: .claude, accounts: { [] })
        #expect(step == .ended(.failed("x"), trashed: false))
        #expect(keychain.servicesRead.count == 1)
        #expect(fixture.maker.trashed.isEmpty)
    }
}

/// A press that waited for the try before of its folder goes on when that try
/// only moved its folder away, so the plan now makes the folder (spec 4.10).
@Suite(.serialized, .timeLimit(.minutes(1))) struct WaitedPressPlanTests {
    func pressAfterEarlierFlowEnded(waited: Bool) async throws -> (plan: AccountCreationPlan?, form: NewAccountForm, fixture: NewAccountFolderCleanupTests) {
        let fixture = NewAccountFolderCleanupTests()
        let prior = try await fixture.press(.codex, "again")
        let run = prior.beginRun()
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "again", accounts: [])
        let before = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        let accepted = form.accept(before, for: edit)
        try #require(accepted && before.plan?.createsFolder == false)
        let press = try #require(form.submission)
        if waited { form.waitForEarlierFlow(press) }
        _ = await prior.ended(run, .cancelled, accounts: { [] })
        await NewAccountFolder.waitForEarlierFlows(at: prior.path)
        form.endWait()
        let fresh = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        try #require(fresh.plan?.createsFolder == true)
        let flow = NewAccountFolder(creation: fixture.creation, maker: fixture.maker)
        let plan = try form.startLogin(after: fresh, for: press, accounts: [], creation: fixture.creation, maker: flow)
        return (plan, form, fixture)
    }

    @Test func aPressThatWaitedGoesOnToMakeTheFolder() async throws {
        let (plan, form, fixture) = try await pressAfterEarlierFlowEnded(waited: true)
        #expect(plan?.createsFolder == true)
        #expect(form.sheet.problem == nil)
        #expect(fixture.maker.log.first == .folder(fixture.machine.home + "/.codex-again"))
    }

    @Test func aPressThatDidNotWaitIsAskedAgain() async throws {
        let (plan, form, _) = try await pressAfterEarlierFlowEnded(waited: false)
        #expect(plan == nil)
        #expect(form.sheet.problem == AddAccountSheet.planChanged)
        #expect(form.submission != nil)
    }
}
