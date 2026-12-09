import Foundation
import Testing
@testable import UsageCore

/// A new Claude Account made at a path with no folder but a Keychain item
/// left under that spelling: the flow signs the path out first, through
/// `claude auth logout`, and goes on in the folder the sign-out made; a
/// sign-out that does not count starts no login and leaves no folder behind
/// (spec 4.8, AC-8). The CLI is played by `FakeSignOutCLI` as measured
/// (spec 7): it drops the item and remakes the missing folder.
@Suite(.serialized, .timeLimit(.minutes(1))) struct NewAccountLeftoverLoginTests {
    let machine = FakeMachine()
    let maker = RecordingFolderMaker()
    let terminal: FakeLoginTerminal
    let signOut: FakeSignOutCLI

    init() {
        terminal = FakeLoginTerminal(clock: machine.clock)
        signOut = FakeSignOutCLI(machine)
        signOut.install()
        machine.makeShared(".claude/settings.json")
    }

    var environment: Environment {
        var environment = machine.environment
        environment.terminals = terminal
        return environment
    }

    var creation: AccountCreation { AccountCreation(environment: environment) }

    func service(_ path: String) -> String { ClaudeKeychainService.name(home: path, homeDirectory: machine.home) }

    /// The Keychain item a login left for `path`, as Claude Code names it.
    func leaveLogin(at path: String, _ read: KeychainRead = .found("{\"claudeAiOauth\":{\"accessToken\":\"old\"}}")) {
        machine.keychain.items[service(path)] = read
    }

    /// Runs `also` after each sign-out the CLI plays, with the request: the
    /// machine as the sign-out left it.
    func afterSignOut(_ also: @escaping @Sendable (ProcessRequest) -> Void) {
        let inner = machine.processes.handler
        machine.processes.handler = { request in
            let result = try inner(request)
            also(request)
            return result
        }
    }

    struct Pressed {
        var form: NewAccountForm
        let press: NewAccountForm.Check
        let fresh: AddAccountSheet
        let folder: NewAccountFolder
        let cleared: NewAccountFolder.LeftoverLogin
    }

    /// The press as `AddAccountFlow` makes it: the sheet checked, the press
    /// checked again, then the leftover login cleared before anything is made.
    func press(_ name: String, _ provider: Provider = .claude) async throws -> Pressed {
        var form = NewAccountForm(provider: provider)
        let edit = form.edit(provider: provider, name: name, accounts: [])
        let checked = await creation.sheet(provider: provider, name: name, accounts: [])
        let accepted = form.accept(checked, for: edit)
        try #require(accepted && checked.canLogIn)
        let press = try #require(form.submission)
        let fresh = await creation.sheet(provider: provider, name: name, accounts: [])
        let plan = try #require(fresh.plan)
        let folder = NewAccountFolder(creation: creation, maker: maker)
        let cleared = await folder.clearLeftoverLogin(before: plan)
        return Pressed(form: form, press: press, fresh: fresh, folder: folder, cleared: cleared)
    }

    func startLogin(_ pressed: inout Pressed) throws -> AccountCreationPlan? {
        try pressed.form.startLogin(after: pressed.fresh, for: pressed.press, accounts: [], creation: creation, maker: pressed.folder)
    }

    func runLogin(_ pressed: Pressed, _ provider: Provider = .claude) async throws -> NewAccountFolder.Step {
        let run = try #require(pressed.folder.beginRun())
        return await pressed.folder.run(run, provider: provider, method: .browser, cli: CLILogin(environment: environment), accounts: { [] }, conversation: nil)
    }

    var exists: (String) -> Bool { { FileManager.default.fileExists(atPath: $0) } }

    // MARK: Signed out, then the login

    @Test func aLeftoverLoginIsSignedOutBeforeAnyFolderAndTheLoginGoesOnInTheFolderItMade() async throws {
        let path = machine.path(".claude-again")
        leaveLogin(at: path)
        let folderAtSignOut = Box<Bool>()
        let inner = machine.processes.handler
        machine.processes.handler = { request in
            folderAtSignOut.set(FileManager.default.fileExists(atPath: path))
            return try inner(request)
        }
        let service = service(path)
        let machine = machine
        terminal.login = { _ in machine.keychainCredential(["accessToken": "new"], service: service) }

        var pressed = try await press("again")

        #expect(pressed.cleared == .cleared)
        #expect(folderAtSignOut.value == false)
        #expect(signOut.signOuts.count == 1)
        #expect(signOut.signOuts.first?.environment?["CLAUDE_CONFIG_DIR"] == path)
        let plan = try startLogin(&pressed)
        #expect(plan?.folder == path)
        #expect(pressed.form.sheet.problem == nil)
        // The folder is the one the sign-out made, not one made over it.
        #expect(!maker.log.contains(.folder(path)))
        #expect(maker.log.contains(.link(path + "/settings.json", to: machine.path(".claude/settings.json"))))
        #expect(exists(path + "/.claude.json"))

        let step = try await runLogin(pressed)

        #expect(step == .loggedIn)
        #expect(terminal.requests.count == 1)
        #expect(terminal.requests.first?.environment["CLAUDE_CONFIG_DIR"] == path)
        #expect(exists(path))
    }

    /// The folder the sign-out made is the flow's: a login that fails after it
    /// moves it to the Trash by the usual rule.
    @Test func aLoginThatFailsAfterTheSignOutTrashesTheFolderTheSignOutMade() async throws {
        let path = machine.path(".claude-retry")
        leaveLogin(at: path)
        terminal.exitCode = 1

        var pressed = try await press("retry")
        #expect(pressed.cleared == .cleared)
        _ = try #require(try startLogin(&pressed))
        let step = try await runLogin(pressed)

        #expect(step == .ended(.failed("로그인하지 못했어요 (종료 코드 1)"), trashed: true))
        #expect(maker.trashed == [path])
        #expect(!exists(path))
    }

    @Test(arguments: [KeychainRead.blocked, .failed("interaction not allowed")])
    func aKeychainThatCannotBeReadCountsAsALeftoverLogin(_ read: KeychainRead) async throws {
        let path = machine.path(".claude-unread")
        leaveLogin(at: path, read)

        let pressed = try await press("unread")

        #expect(signOut.signOuts.count == 1)
        #expect(pressed.cleared == .cleared)
    }

    // MARK: Nothing to clear

    @Test func noLeftoverLoginRunsNoSignOut() async throws {
        var pressed = try await press("clean")

        #expect(pressed.cleared == .none)
        #expect(signOut.signOuts.isEmpty)
        _ = try #require(try startLogin(&pressed))
        #expect(maker.log.contains(.folder(machine.path(".claude-clean"))))
    }

    /// Codex keeps its login only in the folder's `auth.json`: no sign-out,
    /// even with a Claude item under the same path.
    @Test func codexHasNoSignOutStep() async throws {
        let path = machine.path(".codex-work2")
        leaveLogin(at: path)

        let pressed = try await press("work2", .codex)

        #expect(pressed.cleared == .none)
        #expect(signOut.signOuts.isEmpty)
    }

    @Test func aFolderThereWithALiveLoginIsStillRefused() async throws {
        let path = machine.path(".claude-live")
        machine.makeFolder(".claude-live")
        leaveLogin(at: path)

        let sheet = await creation.sheet(provider: .claude, name: "live", accounts: [])

        #expect(sheet.problem == AddAccountSheet.alreadyLoggedIn)
        #expect(sheet.plan == nil)
        #expect(signOut.signOuts.isEmpty)
    }

    // MARK: A sign-out that does not count

    @Test func aSignOutThatFailsStartsNoLoginAndMakesNoFolder() async throws {
        let path = machine.path(".claude-stuck")
        leaveLogin(at: path)
        signOut.behavior = .exits(1)

        let pressed = try await press("stuck")

        #expect(pressed.cleared == .notCleared(.exitCode(1), trashed: false))
        #expect(!exists(path))
        #expect(pressed.folder.beginRun() == nil)
        #expect(maker.log.isEmpty)
    }

    /// The CLI remade the folder but the item stayed: the folder it made, with
    /// no login file in it, goes to the Trash although the Keychain still
    /// answers for it.
    @Test func aFolderTheFailedSignOutMadeGoesToTheTrash() async throws {
        let path = machine.path(".claude-half")
        leaveLogin(at: path)
        let service = service(path)
        let machine = machine
        afterSignOut { _ in machine.keychain.items[service] = .found("{}") }

        let pressed = try await press("half")

        #expect(pressed.cleared == .notCleared(.loginRemains, trashed: true))
        #expect(maker.trashed == [path])
        #expect(!exists(path))
        #expect(pressed.folder.beginRun() == nil)
    }

    /// A login file anywhere in the folder the failed sign-out made keeps it.
    @Test func aFolderTheFailedSignOutMadeWithALoginFileInsideStays() async throws {
        let path = machine.path(".claude-kept")
        leaveLogin(at: path)
        let service = service(path)
        let machine = machine
        afterSignOut { _ in
            machine.keychain.items[service] = .found("{}")
            try? FileManager.default.createDirectory(atPath: path + "/backups/inner", withIntermediateDirectories: true)
            try? Data("{}".utf8).write(to: URL(fileURLWithPath: path + "/backups/inner/.credentials.json"))
        }

        let pressed = try await press("kept")

        #expect(pressed.cleared == .notCleared(.loginRemains, trashed: false))
        #expect(maker.trashed.isEmpty)
        #expect(exists(path + "/backups/inner/.credentials.json"))
    }
}
