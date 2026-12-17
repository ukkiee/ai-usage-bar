import Foundation
import Testing
@testable import UsageCore

/// "Sign In Again" of a Codex login another Mac holds too (ADR 0006): `codex login`
/// revokes the login it finds in the folder before it starts, which would end
/// it on the other Mac as well. The folder's `auth.json` is set aside first.
@Suite(.timeLimit(.minutes(1))) struct LoginSyncReloginTests {
    let machine = FakeMachine()
    let terminal: FakeLoginTerminal
    /// Whether `auth.json` was in the folder as the CLI started.
    let sawLogin = Box<Bool>()

    init() {
        terminal = FakeLoginTerminal(clock: machine.clock)
        machine.installCommand("codex", in: "/opt/homebrew/bin")
        machine.variables = ["PATH": "/usr/bin:/bin", "HOME": machine.home]
        machine.makeCodexAccount(".codex-work", token: "shared", refreshToken: "shared-r")
    }

    var home: String { machine.path(".codex-work") }

    func relogin(setsAside: Bool = false, account: AccountSnapshot? = nil, writesLogin: Bool) async -> CLILoginOutcome {
        let home = home, machine = machine, sawLogin = sawLogin
        terminal.login = { _ in
            sawLogin.set(FileManager.default.fileExists(atPath: home + "/auth.json"))
            if writesLogin { machine.writeJSON(Codex.auth(token: "new", refreshToken: "new-r", accountID: "a"), to: home + "/auth.json") }
        }
        terminal.exitCode = writesLogin ? 0 : 1
        var environment = machine.environment
        environment.terminals = terminal
        let cli = CLILogin(environment: environment)
        let runs = account.map { ReloginRuns(cli: cli, account: $0) } ?? ReloginRuns(cli: cli, provider: .codex, home: home, setsAsideLogin: setsAside)
        return await runs.run(method: .browser, conversation: nil)
    }

    var refreshToken: String? { CodexAuth.read(home: home, files: machine.files)?.refreshToken }

    @Test func aSharedLoginIsSetAsideBeforeCodexStarts() async {
        let outcome = await relogin(setsAside: true, writesLogin: true)

        #expect(outcome == .loggedIn)
        #expect(sawLogin.value == false)
        #expect(refreshToken == "new-r")
        #expect(FileManager.default.fileExists(atPath: home + "/" + CodexAuthFile.asideName))
    }

    @Test func aLoginThatEndsWithoutOneBringsTheSharedLoginBack() async {
        _ = await relogin(setsAside: true, writesLogin: false)

        #expect(sawLogin.value == false)
        #expect(refreshToken == "shared-r")
        #expect(!FileManager.default.fileExists(atPath: home + "/" + CodexAuthFile.asideName))
    }

    /// Seen on another Mac once, a login is set aside even when no file shows
    /// that Mac any more, as a removal does not sign it out (`SharedLogin`).
    @Test(arguments: [true, false])
    func aLoginOnceSeenElsewhereIsSetAside(seen: Bool) async {
        let lineage = LoginLineage(environment: machine.environment)
        _ = lineage.observe(home: home, identity: SyncMac.identity, head: sha("shared-r"))
        if seen { lineage.noteShared(home: home) }
        var account = AccountSnapshot(provider: .codex, home: home, name: "work", isDefault: false)
        account.loginSync = .alone

        _ = await relogin(account: account, writesLogin: true)

        #expect(sawLogin.value == !seen)
    }

    @Test func aLoginNotSharedIsLeftWhereItIs() async {
        _ = await relogin(setsAside: false, writesLogin: true)

        #expect(sawLogin.value == true)
    }
}
