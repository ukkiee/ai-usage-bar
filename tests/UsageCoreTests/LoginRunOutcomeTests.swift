import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// A run's success is told only for a CLI that exited 0 with a login read
/// from the folder, a switch on its last output too.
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

    /// "Sign In Again" judges its run the same way: a Keychain that could not be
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

/// "Sign In Again" judges the run a switch replaced where a new Account does:
/// one that had logged in by then is told once and no further CLI starts.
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
/// login that may be there.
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
