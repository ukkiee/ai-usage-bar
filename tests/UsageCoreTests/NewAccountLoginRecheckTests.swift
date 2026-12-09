import Foundation
import Testing
@testable import UsageCore

/// The Keychain's answer to a new Account's last look may take seconds; what
/// happens to the folder while it waits is still seen before the CLI starts.
final class HookKeychain: KeychainReader, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    /// Runs on each read, numbered from 1, before the answer: no item.
    let onRead: @Sendable (Int) -> Void

    init(onRead: @escaping @Sendable (Int) -> Void) { self.onRead = onRead }

    var count: Int { lock.withLock { reads } }

    func readGenericPassword(service: String) async -> KeychainRead {
        let number = lock.withLock { reads += 1; return reads }
        onRead(number)
        return .notFound
    }
}

/// A CLI that has exited when the terminal closes: it answers its exit code
/// (none, as a signal leaves it) at once, and its group takes a while to end.
final class LateCleanupTerminal: TerminalLauncher, TerminalSession, TerminalExitStatus, @unchecked Sendable {
    let clock: FakeClock
    /// Seconds in when the terminal closes.
    let closesAfter: TimeInterval
    /// Whether the wait for the exit code uses all the time it is given.
    let waitsForExit: Bool
    private let lock = NSLock()
    private var started = 0

    init(clock: FakeClock, closesAfter: TimeInterval, waitsForExit: Bool) {
        self.clock = clock
        self.closesAfter = closesAfter
        self.waitsForExit = waitsForExit
    }

    var starts: Int { lock.withLock { started } }

    func start(_ request: TerminalRequest) throws -> any TerminalSession {
        lock.withLock { started += 1 }
        return self
    }
    func read(waiting seconds: Double) async -> TerminalRead {
        clock.advance(by: closesAfter)
        return .exited
    }
    func write(_ data: Data) async {}
    func stop(grace: Double) async -> Bool {
        clock.advance(by: 2)
        return true
    }
    func exitStatus(within seconds: Double) async -> Int32? {
        if waitsForExit { clock.advance(by: seconds) }
        return nil
    }
}

/// Spec 4.10 device-code line, AC-28·43: a new Account's first CLI and a switch
/// between the two ways both refuse a folder holding a login, looked at just
/// before the start; AC-42: a folder a login holds is kept by its real path.
@Suite(.serialized, .timeLimit(.minutes(1))) struct NewAccountLoginRecheckTests {
    enum LoginFile: CaseIterable, Sendable { case codex, claude }

    let machine = FakeMachine()

    func login(_ terminal: any TerminalLauncher, keychain: (any KeychainReader)? = nil, command: String = "codex") -> CLILogin {
        machine.installCommand(command, in: machine.home + "/.local/bin")
        var environment = machine.environment
        environment.terminals = terminal
        if let keychain { environment.keychain = keychain }
        return CLILogin(environment: environment)
    }

    /// How many Keychain names an existing folder is asked under: its path,
    /// Foundation's real path and `realpath(3)`'s, told apart. Under /tmp and
    /// /var, where test folders live, the two real paths differ by /private.
    func keychainNames(_ folder: String) -> Int {
        let path = machine.path(folder)
        var names: Set<String> = [path, URL(fileURLWithPath: path).resolvingSymlinksInPath().path]
        if let resolved = realpath(path, nil) {
            names.insert(String(cString: resolved))
            free(resolved)
        }
        return names.count
    }

    func write(_ file: LoginFile, in folder: String) {
        switch file {
        case .codex: machine.makeCodexAccount(folder)
        case .claude: machine.makeClaudeAccount(folder)
        }
    }

    @Test(arguments: LoginFile.allCases, [LoginMethod.browser, .deviceCode])
    func aLoginWrittenWhileTheKeychainAnswersStopsTheFirstCLI(file: LoginFile, method: LoginMethod) async throws {
        machine.makeFolder(".codex-2")
        let keychain = HookKeychain { _ in self.write(file, in: ".codex-2") }
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal, keychain: keychain)

        let outcome = await cli.run(.codex, home: machine.path(".codex-2"), method: method, newAccount: true)

        #expect(keychain.count == keychainNames(".codex-2"))
        #expect(outcome == .failed(AddAccountSheet.alreadyLoggedIn))
        #expect(terminal.requests.isEmpty)
    }

    @Test(arguments: LoginFile.allCases, [LoginMethod.browser, .deviceCode])
    func aLoginWrittenWhileTheKeychainAnswersStopsTheSwitch(file: LoginFile, first: LoginMethod) async throws {
        machine.makeFolder(".codex-2")
        // The first run asks every name; the switch's first read writes the login.
        let names = keychainNames(".codex-2")
        let keychain = HookKeychain { number in if number == names + 1 { self.write(file, in: ".codex-2") } }
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal, keychain: keychain)
        let home = machine.path(".codex-2")
        let second: LoginMethod = first == .browser ? .deviceCode : .browser
        let running = Task { await cli.run(.codex, home: home, method: first, newAccount: true) }
        try await machine.waitUntil("the first CLI") { terminal.requests.count == 1 }

        running.cancel()
        let outcome = Box<CLILoginOutcome>()
        let switched = Task { outcome.set(await cli.run(.codex, home: home, method: second, newAccount: true)) }
        try await machine.waitUntil("the switch ended or started") { outcome.value != nil || terminal.requests.count == 2 }
        switched.cancel()
        _ = await switched.value
        _ = await running.value

        #expect(keychain.count == 2 * names)
        #expect(outcome.value == .failed(AddAccountSheet.alreadyLoggedIn))
        #expect(terminal.requests.count == 1)
    }

    @Test func anEmptyFolderStartsOnceAndLoggingInAgainIsNotLookedAt() async throws {
        machine.makeFolder(".codex-2")
        machine.makeCodexAccount(".codex-work")
        let keychain = HookKeychain { _ in }
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal, keychain: keychain)
        let fresh = Task { await cli.run(.codex, home: machine.path(".codex-2"), newAccount: true) }
        try await machine.waitUntil("the new Account's CLI") { terminal.requests.count == 1 }
        fresh.cancel()
        _ = await fresh.value
        let again = Task { await cli.run(.codex, home: machine.path(".codex-work"), method: .deviceCode) }
        try await machine.waitUntil("the second CLI") { terminal.requests.count == 2 }
        again.cancel()
        _ = await again.value

        #expect(keychain.count == keychainNames(".codex-2"))
        #expect(terminal.requests.count == 2)
    }

    /// A Claude login kept in the Keychain under the real folder's name only:
    /// the folder under its other name holds no file and no item of its own.
    @Test(arguments: [LoginMethod.browser, .deviceCode])
    func aFolderListedUnderAnotherNameIsRefusedAtTheStart(method: LoginMethod) async throws {
        machine.makeKeychainClaudeAccount(".claude-real")
        let listed = await machine.restore().accounts
        #expect(listed.contains { $0.home == machine.path(".claude-real") })
        machine.symlink(".claude-alias", to: machine.path(".claude-real"))
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal, command: "claude")

        let outcome = await cli.run(.claude, home: machine.path(".claude-alias"), method: method, newAccount: true, accounts: { listed })

        #expect(outcome == .failed(AddAccountSheet.alreadyLoggedIn))
        #expect(terminal.requests.isEmpty)
    }

    @Test func aFolderNoListedAccountResolvesToStarts() async throws {
        machine.makeKeychainClaudeAccount(".claude-other")
        let listed = await machine.restore().accounts
        machine.makeFolder(".claude-real")
        machine.symlink(".claude-alias", to: machine.path(".claude-real"))
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal, command: "claude")
        let run = Task { await cli.run(.claude, home: machine.path(".claude-alias"), newAccount: true, accounts: { listed }) }
        try await machine.waitUntil("the CLI") { terminal.requests.count == 1 }
        run.cancel()
        _ = await run.value

        #expect(terminal.requests.count == 1)
    }

    /// The alias a login started under is pointed elsewhere while its CLI
    /// runs: the folder it held then is still kept, matched by real path.
    @Test func theFolderHeldUnderAnAliasStaysKeptWhenTheAliasMoves() async throws {
        machine.makeCodexAccount(".codex-real")
        machine.makeCodexAccount(".codex-other")
        machine.makeCodexAccount(".codex-work")
        let accounts = await machine.restore().accounts
        let real = try #require(accounts.first { $0.name == "codex-real" })
        let work = try #require(accounts.first { $0.name == "codex-work" })
        machine.symlink(".codex-alias", to: machine.path(".codex-real"))
        let terminals = FakeLoginTerminal(clock: machine.clock)
        terminals.hangs = true
        let cli = login(terminals)
        let held = Task { await cli.run(.codex, home: machine.path(".codex-alias")) }
        try await machine.waitUntil("the login's CLI started") { terminals.requests.count == 1 }
        try FileManager.default.removeItem(atPath: machine.path(".codex-alias"))
        machine.symlink(".codex-alias", to: machine.path(".codex-other"))
        let removal = AccountRemoval(environment: machine.environment)
        let trash = FakeTrash()
        FakeSignOutCLI(machine).install([.codex])

        #expect(!removal.mayRemove(real, loginFolder: nil))
        #expect(await removal.remove(real, trasher: trash) == .loggingIn)
        #expect(trash.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: machine.path(".codex-real")))
        #expect(await removal.remove(work, trasher: trash) == .removed)
        #expect(trash.trashed == [work.home])
        held.cancel()
        _ = await held.value
    }

    /// A CLI gone with no exit code before the limit failed, even when ending
    /// its group takes past the limit; one still waited on at the limit is the limit.
    @Test(arguments: [LoginMethod.browser, .deviceCode], [false, true])
    func theLimitIsNamedOnlyWhenTheWaitReachedIt(method: LoginMethod, waitsForExit: Bool) async throws {
        let closesAfter = waitsForExit ? CLILogin.deadline - 2 : CLILogin.deadline - 1
        let terminal = LateCleanupTerminal(clock: machine.clock, closesAfter: closesAfter, waitsForExit: waitsForExit)
        let cli = login(terminal)
        let begun = machine.clock.uptime()

        let outcome = await cli.run(.codex, home: machine.path(".codex-2"), method: method, conversation: LoginConversation())

        #expect(terminal.starts == 1)
        #expect(machine.clock.uptime() - begun > CLILogin.deadline)
        #expect(outcome == .failed(waitsForExit ? CLILogin.timedOut : "로그인하지 못했어요"))
    }
}
