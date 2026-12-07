import Foundation
import Testing
@testable import UsageCore

/// A new Account's login that ends without one moves the folder its flow made,
/// whole, to the Trash once every CLI of the flow has ended, deletes nothing,
/// and touches nothing else (spec 4.10 정리 규칙, AC-28). Runs are begun and run through `NewAccountFolder` the way the
/// app's flow does.
@Suite(.serialized, .timeLimit(.minutes(1))) struct NewAccountFolderCleanupTests {
    let machine = FakeMachine()
    let maker = RecordingFolderMaker()
    let terminal: FakeLoginTerminal

    init() {
        terminal = FakeLoginTerminal(clock: machine.clock)
        machine.installCommand("claude", in: machine.home + "/.local/bin")
        machine.installCommand("codex", in: machine.home + "/.local/bin")
    }

    var environment: Environment {
        var environment = machine.environment
        environment.terminals = terminal
        return environment
    }

    var creation: AccountCreation { AccountCreation(environment: environment) }

    /// The press: plans `~/.<service>-<name>` and makes it.
    func press(_ provider: Provider, _ name: String) async throws -> TriedFolder {
        let plan = try await creation.plan(provider: provider, name: name, accounts: []).get()
        return try TriedFolder.make(plan, creation: creation, maker: maker)
    }

    /// One CLI run of the flow to its end. `listed` are the Accounts listed
    /// when the flow's end looks at the folder.
    static func runToEnd(_ cli: CLILogin, _ folder: TriedFolder, _ run: TriedRun, _ provider: Provider, method: LoginMethod = .browser,
                         listed: [AccountSnapshot] = []) async -> CLILoginOutcome {
        switch await folder.run(run, cli: cli, method: method, accounts: { listed }) {
        case .loggedIn: .loggedIn
        case .ended(let outcome, _): outcome
        // Another run of the flow goes on: this one's end is not the flow's.
        case .continues: .cancelled
        }
    }

    func runToEnd(_ folder: TriedFolder, _ provider: Provider, listed: [AccountSnapshot] = []) async -> CLILoginOutcome {
        await Self.runToEnd(CLILogin(environment: environment), folder, folder.beginRun(), provider, listed: listed)
    }

    /// The X while the CLI waits for the browser.
    func cancelWhileWaiting(_ folder: TriedFolder, _ provider: Provider) async throws -> CLILoginOutcome {
        terminal.hangs = true
        let cli = CLILogin(environment: environment)
        let run = folder.beginRun()
        let login = Task { await Self.runToEnd(cli, folder, run, provider) }
        try await machine.waitUntil("the CLI") { terminal.requests.count == 1 }
        login.cancel()
        return await login.value
    }

    var exists: (String) -> Bool { { FileManager.default.fileExists(atPath: $0) } }

    /// The folder went to the (fake) Trash once, and is there, not deleted.
    func isWholeInTheTrash(_ folder: TriedFolder) -> Bool {
        folder.trashedTo.count == 1 && machine.files.isDirectory(atPath: folder.trashedTo[0])
    }

    /// What the CLIs' groups had been told by the time the folder went.
    func recordStopsAtTrash(_ folder: TriedFolder) -> Box<[Int]> {
        let stops = Box<[Int]>()
        let terminal = terminal
        folder.beforeTrash { _ in stops.set(terminal.sessions.map(\.stops)) }
        return stops
    }

    // MARK: Trashed

    @Test func theXTrashesTheFolderItMadeAfterTheCLIEnded() async throws {
        let folder = try await press(.claude, "x")
        let stops = recordStopsAtTrash(folder)

        let outcome = try await cancelWhileWaiting(folder, .claude)

        #expect(outcome == .cancelled)
        #expect(!exists(folder.path))
        #expect(folder.trashed == [folder.path])
        #expect(isWholeInTheTrash(folder))
        #expect(stops.value == [1])
    }

    @Test func aCLIThatFailsTrashesTheFolderItMade() async throws {
        let folder = try await press(.codex, "fail")
        terminal.exitCode = 1
        let stops = recordStopsAtTrash(folder)

        let outcome = await runToEnd(folder, .codex)

        #expect(outcome == .failed("로그인하지 못했어요 (종료 코드 1)"))
        #expect(!exists(folder.path))
        #expect(folder.trashed == [folder.path])
        #expect(isWholeInTheTrash(folder))
        #expect(stops.value == [1])
    }

    @Test func theTimeLimitTrashesTheFolderItMade() async throws {
        let folder = try await press(.claude, "slow")
        terminal.hangs = true

        let outcome = await runToEnd(folder, .claude)

        #expect(outcome == .failed(CLILogin.timedOut))
        #expect(!exists(folder.path))
        #expect(folder.trashed == [folder.path])
        #expect(isWholeInTheTrash(folder))
    }

    /// Browser, device code, browser again, then the X.
    @Test func switchesKeepTheFolderAndTheXAfterThemTrashesItOnce() async throws {
        let folder = try await press(.codex, "switch")
        terminal.hangs = true
        let cli = CLILogin(environment: environment)
        let stops = recordStopsAtTrash(folder)
        let firstRun = folder.beginRun()
        let browser = Task { await Self.runToEnd(cli, folder, firstRun, .codex) }
        try await machine.waitUntil("the browser CLI") { terminal.requests.count == 1 }

        let secondRun = try #require(folder.switchRun())
        browser.cancel()
        _ = await browser.value
        #expect(exists(folder.path))
        #expect(folder.trashed.isEmpty)

        let device = Task { await Self.runToEnd(cli, folder, secondRun, .codex, method: .deviceCode) }
        try await machine.waitUntil("the device CLI") { terminal.requests.count == 2 }
        let thirdRun = try #require(folder.switchRun())
        device.cancel()
        _ = await device.value
        #expect(exists(folder.path))
        #expect(folder.trashed.isEmpty)

        let again = Task { await Self.runToEnd(cli, folder, thirdRun, .codex) }
        try await machine.waitUntil("the browser CLI again") { terminal.requests.count == 3 }
        again.cancel()
        _ = await again.value

        #expect(!exists(folder.path))
        #expect(folder.trashed == [folder.path])
        #expect(isWholeInTheTrash(folder))
        #expect(stops.value == [1, 1, 1])
    }

    /// A switch pressed once the flow's last CLI ended without a login, while
    /// its folder is looked at, starts no CLI in a folder on its way out.
    @Test func noSwitchStartsOnceTheFlowEnded() async throws {
        let folder = try await press(.codex, "late")
        terminal.exitCode = 1
        let switched = Box<Bool>()
        folder.beforeTrash { _ in switched.set(folder.beginsAnotherRun()) }

        _ = await runToEnd(folder, .codex)

        #expect(switched.value == false)
        #expect(!folder.beginsAnotherRun())
        #expect(!exists(folder.path))
    }

    @Test func linksInTheTrashedFolderLeaveWhatTheyPointAt() async throws {
        machine.makeShared(".codex/config.toml")
        machine.makeShared(".codex/sessions/2026/a.jsonl")
        let folder = try await press(.codex, "links")
        #expect(maker.log.contains(.link(folder.path + "/sessions", to: machine.path(".codex/sessions"))))
        terminal.exitCode = 1

        _ = await runToEnd(folder, .codex)

        #expect(!exists(folder.path))
        let place = try #require(folder.trashedTo.first)
        #expect(FileManager.default.destinationOfSymbolicLinkOrNil(place + "/sessions") == machine.path(".codex/sessions"))
        #expect(try String(contentsOfFile: machine.path(".codex/config.toml"), encoding: .utf8) == "{}")
        #expect(try String(contentsOfFile: machine.path(".codex/sessions/2026/a.jsonl"), encoding: .utf8) == "{}")
    }

    // MARK: Kept

    @Test func aFolderThatWasThereIsKept() async throws {
        machine.makeFolder(".claude-old")
        let folder = try await press(.claude, "old")

        _ = try await cancelWhileWaiting(folder, .claude)

        #expect(exists(folder.path))
        #expect(folder.trashed.isEmpty)
    }

    enum Login: CaseIterable, Sendable { case codexFile, claudeFile, keychainItem, keychainBlocked, keychainFailed }

    @Test(arguments: Login.allCases)
    func aFolderThatMayHoldALoginIsKept(_ login: Login) async throws {
        let provider: Provider = login == .codexFile ? .codex : .claude
        let folder = try await press(provider, "held")
        let service = ClaudeKeychainService.name(home: folder.path, homeDirectory: machine.home)
        let keychain = machine.keychain
        terminal.exitCode = 1
        terminal.login = { _ in
            switch login {
            case .codexFile: try! Data("{}".utf8).write(to: URL(fileURLWithPath: folder.path + "/auth.json"))
            case .claudeFile: try! Data("{}".utf8).write(to: URL(fileURLWithPath: folder.path + "/.credentials.json"))
            case .keychainItem: keychain.items[service] = .found("{}")
            case .keychainBlocked: keychain.items[service] = .blocked
            case .keychainFailed: keychain.items[service] = .failed("timed out")
            }
        }

        _ = await runToEnd(folder, provider)

        #expect(exists(folder.path))
        #expect(folder.trashed.isEmpty)
    }

    @Test func aFolderMadeAgainAtThePathIsKept() async throws {
        let folder = try await press(.codex, "again")
        terminal.exitCode = 1
        terminal.login = { _ in
            try! FileManager.default.removeItem(atPath: folder.path)
            try! FileManager.default.createDirectory(atPath: folder.path, withIntermediateDirectories: false)
        }

        _ = await runToEnd(folder, .codex)

        #expect(exists(folder.path))
        #expect(folder.trashed.isEmpty)
    }

    @Test func aLinkPutAtThePathIsKeptWithItsTarget() async throws {
        let folder = try await press(.codex, "linked")
        let elsewhere = machine.path("elsewhere")
        terminal.exitCode = 1
        terminal.login = { _ in
            try! FileManager.default.removeItem(atPath: folder.path)
            try! FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: false)
            try! Data("keep".utf8).write(to: URL(fileURLWithPath: elsewhere + "/keep.txt"))
            try! FileManager.default.createSymbolicLink(atPath: folder.path, withDestinationPath: elsewhere)
        }

        _ = await runToEnd(folder, .codex)

        #expect(FileManager.default.destinationOfSymbolicLinkOrNil(folder.path) == elsewhere)
        #expect(try String(contentsOfFile: elsewhere + "/keep.txt", encoding: .utf8) == "keep")
        #expect(folder.trashed.isEmpty)
    }

    @Test func aFolderAnotherLoginHoldsUnderAnotherNameIsKept() async throws {
        let folder = try await press(.claude, "shared")
        machine.symlink(".claude-alias", to: folder.path)
        let alias = machine.path(".claude-alias")
        let taken = await FolderLogins.shared.enter(alias, real: machine.files.resolvingSymlinks(inPath: alias))
        #expect(taken)
        defer { FolderLogins.shared.leave(alias) }
        terminal.exitCode = 1

        _ = await runToEnd(folder, .claude)

        #expect(exists(folder.path))
        #expect(folder.trashed.isEmpty)
    }

    @Test func aFolderAListedAccountUsesUnderAnotherNameIsKept() async throws {
        let folder = try await press(.claude, "listed")
        machine.symlink(".claude-alias", to: folder.path)
        let account = AccountSnapshot(provider: .claude, home: machine.path(".claude-alias"), name: "claude-alias", isDefault: false)
        terminal.exitCode = 1

        _ = await runToEnd(folder, .claude, listed: [account])

        #expect(exists(folder.path))
        #expect(folder.trashed.isEmpty)
    }

    @Test func aLoginKeepsTheFolder() async throws {
        let folder = try await press(.codex, "done")
        let machine = machine
        terminal.login = { _ in machine.makeCodexAccount(".codex-done") }

        let outcome = await runToEnd(folder, .codex)

        #expect(outcome == .loggedIn)
        #expect(exists(folder.path))
        #expect(folder.trashed.isEmpty)
    }

    @Test func theXOnLoggingInAgainKeepsTheFolder() async throws {
        machine.makeClaudeAccount(".claude-work")
        let home = machine.path(".claude-work")
        terminal.hangs = true
        let cli = CLILogin(environment: environment)
        let login = Task { await cli.run(.claude, home: home) }
        try await machine.waitUntil("the CLI") { terminal.requests.count == 1 }
        login.cancel()

        #expect(await login.value == .cancelled)
        #expect(exists(home + "/.credentials.json"))
        #expect(maker.log.isEmpty)
    }

    /// The name screen's checks only look: its X has nothing to move.
    @Test func theNameScreenMakesNoFolder() async throws {
        let name = creation.nextFreeName(.codex, accounts: [])
        let sheet = await creation.sheet(provider: .codex, name: name, accounts: [])

        #expect(sheet.canLogIn)
        #expect(!exists(machine.path(".codex-" + name)))
        #expect(machine.files.writes.isEmpty)
        #expect(maker.log.isEmpty)
    }
}

private extension FileManager {
    func destinationOfSymbolicLinkOrNil(_ path: String) -> String? { try? destinationOfSymbolicLink(atPath: path) }
}
