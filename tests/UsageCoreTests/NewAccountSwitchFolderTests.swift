import Foundation
import Testing
@testable import UsageCore

/// A new Account's CLI never starts in a folder holding a login of either
/// service (spec 4.10, AC-28·43): switching between the browser and the device
/// code looks at the folder again once the run before it is gone.
@Suite(.serialized, .timeLimit(.minutes(1))) struct NewAccountSwitchFolderTests {
    enum Found: CaseIterable, Sendable { case codexFile, claudeFile, claudeKeychain }

    let machine = FakeMachine()

    func login(_ terminal: OrderedLoginTerminal) -> CLILogin {
        machine.installCommand("codex", in: machine.home + "/.local/bin")
        var environment = machine.environment
        environment.terminals = terminal
        return CLILogin(environment: environment)
    }

    func appear(_ found: Found, in folder: String) {
        switch found {
        case .codexFile: machine.makeCodexAccount(folder)
        case .claudeFile: machine.makeClaudeAccount(folder)
        case .claudeKeychain: machine.makeKeychainClaudeAccount(folder)
        }
    }

    @Test(arguments: Found.allCases, [LoginMethod.browser, .deviceCode])
    func aLoginThatAppearedStopsTheSwitch(found: Found, first: LoginMethod) async throws {
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal)
        let home = machine.path(".codex-2")
        let second: LoginMethod = first == .browser ? .deviceCode : .browser
        let running = Task { await cli.run(.codex, home: home, method: first, newAccount: true) }
        try await machine.waitUntil("the first CLI") { terminal.requests.count == 1 }
        appear(found, in: ".codex-2")

        running.cancel()
        let outcome = Box<CLILoginOutcome>()
        let switched = Task { outcome.set(await cli.run(.codex, home: home, method: second, newAccount: true)) }
        // Either it ends at the look, or a second CLI starts: then it is let go.
        try await machine.waitUntil("the switch ended or started") { outcome.value != nil || terminal.requests.count == 2 }
        switched.cancel()
        _ = await switched.value
        _ = await running.value

        #expect(outcome.value == .failed(AddAccountSheet.alreadyLoggedIn))
        #expect(terminal.requests.count == 1)
        #expect(terminal.log == ["start " + (first == .browser ? "login" : "login --device-auth"), "stop 0"])
    }

    @Test func aSwitchInAFolderWithNoLoginStartsOnce() async throws {
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal)
        let home = machine.path(".codex-2")
        machine.makeFolder(".codex-2")
        let browser = Task { await cli.run(.codex, home: home, newAccount: true) }
        try await machine.waitUntil("the browser CLI") { terminal.requests.count == 1 }

        browser.cancel()
        let device = Task { await cli.run(.codex, home: home, method: .deviceCode, newAccount: true) }
        try await machine.waitUntil("the device CLI") { terminal.requests.count == 2 }
        device.cancel()
        _ = await browser.value
        _ = await device.value

        #expect(terminal.log == ["start login", "stop 0", "start login --device-auth", "stop 1"])
    }

    @Test func loggingInAgainStillStartsOverItsOwnLogin() async throws {
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal)
        machine.makeCodexAccount(".codex-work")
        let home = machine.path(".codex-work")
        let device = Task { await cli.run(.codex, home: home, method: .deviceCode) }
        try await machine.waitUntil("the device CLI") { terminal.requests.count == 1 }
        device.cancel()
        _ = await device.value

        #expect(terminal.log == ["start login --device-auth", "stop 0"])
    }
}
