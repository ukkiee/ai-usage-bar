import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// A terminal whose program reads no input: a write waits until the session
/// is stopped, the way a full pseudo-terminal holds a writer.
private final class UnreadTerminal: TerminalLauncher, TerminalSession, @unchecked Sendable {
    let writeGate = Gate()
    let stopped = Box<Bool>()

    func start(_ request: TerminalRequest) throws -> any TerminalSession { self }
    func read(waiting seconds: Double) async -> TerminalRead {
        try? await Task.sleep(nanoseconds: 1_000_000)
        return .quiet
    }
    func write(_ data: Data) async { writeGate.hold() }
    func stop(grace: Double) async -> Bool {
        stopped.set(true)
        writeGate.open()
        return true
    }
}

/// The X and the 15-minute limit end a login whenever they come (spec 4.10,
/// AC-41): while a code waits to be written, and while the login the CLI
/// left is checked after it exits.
///
/// Fakes stand for the terminal and the Keychain here; the live terminal's
/// part (a write giving up on stop, the program's group ended) is in
/// `PTYLauncherTests` and `CLILoginPTYTests`.
@Suite(.timeLimit(.minutes(1))) struct CLILoginLifetimeTests {
    @Test(.holdsAThread, arguments: [true, false])
    func aWriteTheCLINeverReadsDoesNotHoldUpTheXOrTheLimit(cancels: Bool) async throws {
        let machine = FakeMachine()
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        let terminal = UnreadTerminal()
        var environment = machine.environment
        environment.terminals = terminal
        let conversation = LoginConversation()
        conversation.send(code: "ab#xy")
        let home = machine.home
        let run = Task { await CLILogin(environment: environment).run(.claude, home: home, conversation: conversation) }
        try await machine.waitUntil("the write under way") { terminal.writeGate.reached }

        if cancels { run.cancel() } else { machine.clock.advance(by: CLILogin.deadline + 1) }
        let outcome = try await machine.finish(run, "the login")

        #expect(terminal.stopped.value == true)
        #expect(outcome == (cancels ? .cancelled : .failed("시간이 초과돼 로그인을 중단했어요")))
    }

    @Test(.holdsAThread) func theXWhileTheLoginIsCheckedIsACancel() async throws {
        let machine = FakeMachine()
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        let keychain = KeychainThatActsFirst(machine.keychain)
        let gate = Gate()
        keychain.beforeNextRead { gate.hold() }
        var environment = machine.environment
        environment.keychain = keychain
        environment.terminals = FakeLoginTerminal(clock: machine.clock)
        let home = machine.home + "/.claude"
        let run = Task { await CLILogin(environment: environment).run(.claude, home: home) }
        try await machine.waitUntil("the check") { gate.reached }

        run.cancel()
        gate.open()
        let outcome = try await machine.finish(run, "the login")

        #expect(outcome == .cancelled)
    }
}
