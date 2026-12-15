import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// What the login screen shows follows the CLI (spec 4.10, AC-41): an ask
/// again counts once the code is written, the latest progress wins, and a new
/// run starts clean.
@Suite(.timeLimit(.minutes(1))) struct LoginScreenOrderTests {
    @Test func anAskAgainBeforeTheCodeIsWrittenWaitsForTheWrite() {
        let conversation = LoginConversation()
        conversation.received(Data(LoginOutputTests.claudeOutput.utf8))
        #expect(conversation.send(code: "ab#xy") == .sent)
        #expect(conversation.takeInput() != nil)
        conversation.received(Data("\r\nInvalid code.\r\nPaste code here > ".utf8))
        #expect(!conversation.progress.asksCodeAgain)
        #expect(!conversation.canSend)

        conversation.written()

        #expect(conversation.progress.asksCodeAgain)
        #expect(conversation.canSend)
    }

    /// The link's change is told after the code's: the screen keeps the code
    /// field off.
    @Test func aLateToldLinkDoesNotTurnTheCodeFieldBackOn() async throws {
        let gate = Gate()
        let screen = Box<LoginScreen>()
        screen.set(LoginScreen(provider: .claude))
        let holder = Box<LoginConversation>()
        let conversation = LoginConversation { progress in
            if progress.link != nil && !progress.waitsForAnswer { gate.hold() }
            guard let current = holder.value, var shown = screen.value else { return }
            shown.show(progressOf: current)
            screen.set(shown)
        }
        holder.set(conversation)
        let receive = Task.detached { conversation.received(Data("https://login.example/\n".utf8)) }
        defer { gate.open() }
        let machine = FakeMachine()
        try await machine.waitUntil("the link's change told") { gate.reached }
        #expect(conversation.send(code: "ab#xy") == .sent)
        gate.open()
        await receive.value

        #expect(screen.value?.canSendCode == false)
        #expect(screen.value?.link == "https://login.example/")
    }

    @Test func aNewRunDropsTheLastRunsRefusal() {
        let conversation = LoginConversation()
        var screen = LoginScreen(provider: .claude)
        screen.paste("bad\nline", to: conversation)
        #expect(screen.problem == LoginScreen.codeNotOneLine)

        screen.begin()

        #expect(screen.problem == nil)
        #expect(screen.code == "")
        #expect(screen.progress == LoginProgress())
    }
}

/// A login group the X let go is ended with SIGKILL when the app exits first.
@Suite(.serialized, .timeLimit(.minutes(1))) final class LiveGroupsTests {
    let machine = FakeMachine()

    @Test func theAppsExitKillsAGroupThatIgnoresTerm() async throws {
        let script = machine.home + "/stubborn"
        try Data("#!/bin/sh\ntrap '' TERM\ntouch started\nwhile :; do sleep 0.05; done\n".utf8).write(to: URL(fileURLWithPath: script))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        let session = try #require(try PTYLauncher().start(TerminalRequest(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"], currentDirectory: machine.home)) as? PTYSession)
        let group = session.processIdentifier
        defer { killpg(group, SIGKILL) }
        try await machine.waitUntil("the program running") { FileManager.default.fileExists(atPath: machine.home + "/started") }
        // Its own list: the shared one holds the other tests' terminals too.
        let groups = LiveGroups()
        groups.add(group)

        groups.killAll()
        _ = await session.exitStatus(within: 2)
        for _ in 0..<100 where killpg(group, 0) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }

        #expect(killpg(group, 0) != 0)
        await session.stop(grace: 0.1)
    }
}
