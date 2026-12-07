import Foundation
import Testing
@testable import UsageCore

/// A form whose screens came back as the login screen alone (the panel was
/// reopened while its login ran) is still the form: after the run failed, a
/// retry press still checking ends with any way off, and starts no CLI. A
/// login already running goes on (spec 4.10, 4.15).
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

/// "다시 로그인" judges the run a switch replaced where a new Account does:
/// one that had logged in by then is told once and no further CLI starts
/// (spec 4.10, AC-30, AC-43).
@Suite(.serialized, .timeLimit(.minutes(1))) struct ReloginSwitchTests {
    final class Launches: TerminalLauncher, @unchecked Sendable {
        let first: RunOutcomeTests.FinalOutputTerminal
        let later: FakeLoginTerminal
        private let lock = NSLock()
        private var count = 0
        var started: Int { lock.withLock { count } }

        init(first: RunOutcomeTests.FinalOutputTerminal, later: FakeLoginTerminal) {
            self.first = first
            self.later = later
        }

        func start(_ request: TerminalRequest) throws -> any TerminalSession {
            let number = lock.withLock { count += 1; return count }
            return number == 1 ? try first.start(request) : try later.start(request)
        }
    }

    /// The first run's CLI writes a login and exits with `status` (nil: no exit
    /// code yet); the switch comes on its last output. The switch's CLI, if
    /// one starts, exits 1.
    func switchOnTheLastOutput(status: Int32?) async throws -> (outcome: CLILoginOutcome, launches: Int, removalKept: Bool) {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder(".codex-review")
        let home = fixture.machine.path(".codex-review")
        fixture.machine.writeJSON(["tokens": [:]], to: home + "/auth.json")
        let real = fixture.machine.files.resolvingSymlinks(inPath: home)
        let store = SettingsStore(environment: fixture.environment)
        try store.update { $0.removedFolders = [real] }
        let finished = Box<Bool>()
        let drained = Box<Bool>()
        let first = RunOutcomeTests.FinalOutputTerminal(finished: finished, drained: drained, status: status) {
            fixture.machine.makeCodexAccount(".codex-review", token: "renewed")
        }
        fixture.terminal.exitCode = 1
        let launches = Launches(first: first, later: fixture.terminal)
        var environment = fixture.environment
        environment.terminals = launches
        let runs = ReloginRuns(cli: CLILogin(environment: environment), provider: .codex, home: home)
        let running = Task { await runs.run(method: .browser, conversation: nil) }
        try await fixture.machine.waitUntil("the CLI wrote its last output") { finished.value == true }
        // The switch: the running one is let go, then the other way runs.
        running.cancel()
        let next = Task { await runs.run(method: .deviceCode, conversation: nil) }
        drained.set(true)
        #expect(await running.value == .cancelled)
        let outcome = await next.value
        _ = try AccountRemoval(environment: environment).afterLogin(outcome, home: home)
        return (outcome, launches.started, store.load().removedFolders.contains(real))
    }

    @Test func aSwitchAfterAFinishedLoginAgainTellsItAndStartsNoCLI() async throws {
        let (outcome, launches, removalKept) = try await switchOnTheLastOutput(status: 0)
        #expect(outcome == .loggedIn)
        #expect(launches == 1)
        #expect(!removalKept)
    }

    /// Exit code 1, or a CLI with no exit code yet: the switch runs its CLI.
    @Test(arguments: [Int32(1), nil] as [Int32?])
    func aSwitchAfterAFailedOrUnfinishedRunStartsTheOtherWay(status: Int32?) async throws {
        let (outcome, launches, removalKept) = try await switchOnTheLastOutput(status: status)
        #expect(outcome != .loggedIn)
        #expect(launches == 2)
        #expect(removalKept)
    }
}

/// A login is confirmed only by a credential with a token in it, while finding
/// and guarding folders take any credential, an empty one included, as a
/// login that may be there (spec 4.10).
@Suite(.serialized, .timeLimit(.minutes(1))) struct TokenConfirmsLoginTests {
    static func writeCredential(_ provider: Provider, home: String, token: Bool, machine: FakeMachine) {
        switch provider {
        case .claude:
            let oauth: [String: Any] = token ? ["accessToken": "token", "expiresAt": 4_102_444_800_000.0] : [:]
            machine.writeJSON(["claudeAiOauth": oauth], to: home + "/.credentials.json")
        case .codex:
            let tokens: [String: Any] = token ? ["access_token": "token", "refresh_token": "refresh", "account_id": "account"] : [:]
            machine.writeJSON(["tokens": tokens], to: home + "/auth.json")
        }
    }

    @Test(arguments: [Provider.claude, .codex], [false, true])
    func onlyATokenConfirmsALoginAgainAndReturnsTheRemovedFolder(provider: Provider, token: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        let name = "." + provider.rawValue + "-again"
        fixture.machine.makeFolder(name)
        let home = fixture.machine.path(name)
        let real = fixture.machine.files.resolvingSymlinks(inPath: home)
        let store = SettingsStore(environment: fixture.environment)
        try store.update { $0.removedFolders = [real] }
        fixture.terminal.login = { _ in Self.writeCredential(provider, home: home, token: token, machine: fixture.machine) }
        let outcome = await CLILogin(environment: fixture.environment).run(provider, home: home)
        let returned = try AccountRemoval(environment: fixture.environment).afterLogin(outcome, home: home)
        #expect(fixture.terminal.requests.count == 1)
        #expect((outcome == .loggedIn) == token)
        #expect(returned == token)
        #expect(store.load().removedFolders.contains(real) == !token)
    }

    @Test(arguments: [Provider.claude, .codex], [false, true])
    func onlyATokenConfirmsANewAccountsLogin(provider: Provider, token: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(provider, "fresh")
        fixture.terminal.login = { _ in Self.writeCredential(provider, home: tried.path, token: token, machine: fixture.machine) }
        let step = await tried.run(tried.beginRun(), cli: CLILogin(environment: fixture.environment), accounts: { [] })
        #expect(fixture.terminal.requests.count == 1)
        #expect((step == .loggedIn) == token)
    }

    /// An empty credential object may still be a login to keep: finding a
    /// folder and refusing to log in over one take it as one.
    @Test(arguments: [Provider.claude, .codex])
    func anEmptyCredentialStillMayHoldALogin(provider: Provider) async {
        let fixture = NewAccountFolderCleanupTests()
        let name = "." + provider.rawValue + "-empty"
        fixture.machine.makeFolder(name)
        let home = fixture.machine.path(name)
        Self.writeCredential(provider, home: home, token: false, machine: fixture.machine)
        #expect(await AccountLogins.mayHoldLogin(provider, home: home, environment: fixture.environment))
        #expect(!(await AccountLogins.confirmsLogin(provider, home: home, environment: fixture.environment)))
    }
}

/// A press's wait for an earlier flow excuses only that press's first look,
/// and only a plan that changed by the old folder going away (spec 4.10, AC-28).
@Suite(.serialized, .timeLimit(.minutes(1))) struct WaitedPressScopeTests {
    @Test func aNewSharedLinkDuringTheWaitAsksForAnotherPress() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let prior = try await fixture.press(.codex, "again")
        let run = prior.beginRun()
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "again", accounts: [])
        let before = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        let accepted = form.accept(before, for: edit)
        try #require(accepted)
        try #require(before.plan?.createsFolder == false && before.plan?.links.isEmpty == true)
        let press = try #require(form.submission)
        form.waitForEarlierFlow(press)
        fixture.machine.makeShared(".codex/config.toml")
        _ = await prior.ended(run, .cancelled, accounts: { [] })
        await NewAccountFolder.waitForEarlierFlows(at: prior.path)
        form.endWait()
        let fresh = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        try #require(fresh.plan?.createsFolder == true && fresh.plan?.links.map(\.name) == ["config.toml"])
        let made = fixture.maker.log.count
        let flow = NewAccountFolder(creation: fixture.creation, maker: fixture.maker)
        let plan = try form.startLogin(after: fresh, for: press, accounts: [], creation: fixture.creation, maker: flow)
        #expect(plan == nil)
        #expect(form.sheet.problem == AddAccountSheet.planChanged)
        #expect(fixture.maker.log.count == made)
        #expect(!fixture.exists(prior.path + "/config.toml"))
    }

    @Test func aSecondPressOfTheSameEditGetsNoWait() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let prior = try await fixture.press(.codex, "again")
        let run = prior.beginRun()
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "again", accounts: [])
        let accepted = form.accept(await fixture.creation.sheet(provider: .codex, name: "again", accounts: []), for: edit)
        try #require(accepted)
        let first = try #require(form.submission)
        form.waitForEarlierFlow(first)
        fixture.machine.makeShared(".codex/config.toml")
        form.endWait()
        // The earlier flow still holds its folder: the first press's plan changed otherwise.
        let changed = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        let one = try form.startLogin(after: changed, for: first, accounts: [], creation: fixture.creation, maker: fixture.maker)
        try #require(one == nil && form.sheet.problem == AddAccountSheet.planChanged)
        _ = await prior.ended(run, .cancelled, accounts: { [] })
        try #require(!NewAccountFolder.isEarlierFlowOpen(at: prior.path))
        let second = try #require(form.submission)
        let fresh = await fixture.creation.sheet(provider: .codex, name: "again", accounts: [])
        try #require(fresh.plan?.createsFolder == true)
        let made = fixture.maker.log.count
        let flow = NewAccountFolder(creation: fixture.creation, maker: fixture.maker)
        let two = try form.startLogin(after: fresh, for: second, accounts: [], creation: fixture.creation, maker: flow)
        #expect(two == nil)
        #expect(form.sheet.problem == AddAccountSheet.planChanged)
        #expect(fixture.maker.log.count == made)
    }
}

/// An existing folder reached through a link is asked about under its
/// physical path as `realpath(3)` spells it too (spec 4.10, AC-28).
@Suite(.serialized, .timeLimit(.minutes(1))) struct PhysicalNameKeychainTests {
    /// The target's physical path and the Keychain name for it, worked out
    /// here, not by the product's own naming.
    static func physicalService(of target: String, home: String) throws -> (physical: String, service: String) {
        let resolved = try #require(realpath(target, nil))
        defer { free(resolved) }
        let physical = String(cString: resolved)
        return (physical, ClaudeKeychainService.name(home: physical, homeDirectory: home))
    }

    @Test(arguments: [true, false])
    func anAliasLoggedInUnderItsPhysicalNameIsRefused(loggedIn: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder("store")
        let target = fixture.machine.path("store")
        fixture.machine.link(".claude-display", to: target)
        let alias = fixture.machine.path(".claude-display")
        let (physical, service) = try Self.physicalService(of: target, home: fixture.machine.home)
        // Only the physical spelling: /private/… where Foundation drops /private.
        try #require(physical != URL(fileURLWithPath: alias).resolvingSymlinksInPath().path && physical != alias)
        if loggedIn { fixture.machine.keychain.items[service] = .found("{}") }
        let plan = await fixture.creation.plan(provider: .claude, name: "display", accounts: [])
        let refusal = await fixture.creation.loginRefusal(inFolder: alias, accounts: { [] })
        #expect(((try? plan.get()) == nil) == loggedIn)
        #expect((refusal == AddAccountSheet.alreadyLoggedIn) == loggedIn)
    }

    @Test(arguments: [true, false])
    func noCLIStartsInAnAliasLoggedInUnderItsPhysicalName(loggedIn: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder("store")
        let target = fixture.machine.path("store")
        fixture.machine.link(".claude-display", to: target)
        let tried = try await fixture.press(.claude, "display")
        let (_, service) = try Self.physicalService(of: target, home: fixture.machine.home)
        // Logged in under the physical name after the plan, before the start.
        if loggedIn { fixture.machine.keychain.items[service] = .found("{}") }
        fixture.terminal.exitCode = 1
        _ = await tried.run(tried.beginRun(), cli: CLILogin(environment: fixture.environment), accounts: { [] })
        #expect(fixture.terminal.requests.count == (loggedIn ? 0 : 1))
    }
}

/// The plan's and the start's look at an existing folder ask the Keychain name
/// by name, and a folder gone meanwhile is asked about no more (spec 4.14).
@Suite(.serialized) struct ExistingFolderNamesRecheckTests {
    /// A folder `name` that links to `real` while `present` holds, and is
    /// gone otherwise.
    struct FolderListing: FileSystem {
        let name: String
        let real: String
        let present: Box<Bool>
        func presence(atPath path: String) -> PathPresence { fileExists(atPath: path) ? .present : .absent }
        func fileExists(atPath path: String) -> Bool { present.value == true && (path == name || path == real) }
        func isDirectory(atPath path: String) -> Bool { fileExists(atPath: path) }
        func resolvingSymlinks(inPath path: String) -> String { path == name && present.value == true ? real : path }
        func contentsOfDirectory(atPath path: String) throws -> [String] { [] }
        func symbolicLinkDestination(atPath path: String) -> String? { path == name && present.value == true ? real : nil }
        func contents(atPath path: String) throws -> Data { throw CocoaError(.fileReadNoSuchFile) }
        func createDirectory(atPath path: String) throws { throw CocoaError(.fileWriteNoPermission) }
        func writeAtomically(_ data: Data, toPath path: String) throws { throw CocoaError(.fileWriteNoPermission) }
    }

    @Test(arguments: [true, false])
    func aFolderGoneAfterTheFirstNameIsAskedNoMore(planning: Bool) async {
        let fixture = NewAccountFolderCleanupTests()
        let name = fixture.machine.path(".claude-display")
        let present = Box<Bool>()
        present.set(true)
        let keychain = HookKeychain { number in if number == 1 { present.set(false) } }
        var environment = fixture.environment
        environment.files = FolderListing(name: name, real: fixture.machine.path("store"), present: present)
        environment.keychain = keychain
        let creation = AccountCreation(environment: environment)
        if planning {
            _ = await creation.plan(provider: .claude, name: "display", accounts: [])
        } else {
            _ = await creation.loginRefusal(inFolder: name, accounts: { [] })
        }
        #expect(present.value == false)
        #expect(keychain.count == 1)
    }
}
