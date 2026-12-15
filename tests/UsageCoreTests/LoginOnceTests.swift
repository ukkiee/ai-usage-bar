import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// A terminal whose write of the code waits until the session stops, and
/// whose CLI asks for the code for the first time only while that write is
/// under way.
private final class PausedWriteTerminal: TerminalLauncher, TerminalSession, @unchecked Sendable {
    let gate = Gate()
    private let lock = NSLock()
    private var shownLink = false
    private var shownPrompt = false
    private var lines: [Data] = []
    var written: [Data] { lock.withLock { lines } }

    func start(_ request: TerminalRequest) throws -> any TerminalSession { self }

    func read(waiting seconds: Double) async -> TerminalRead {
        try? await Task.sleep(nanoseconds: 2_000_000)
        return lock.withLock {
            if !shownLink {
                shownLink = true
                return .output(Data("https://signin.example/\n".utf8))
            }
            if gate.reached && !shownPrompt {
                shownPrompt = true
                return .output(Data("\r\nPaste code here".utf8))
            }
            return .quiet
        }
    }

    func write(_ data: Data) async {
        gate.hold()
        lock.withLock { lines.append(data) }
    }

    func stop(grace: Double) async -> Bool {
        gate.open()
        return true
    }
}

/// Starts live terminals and notes, at each start, whether the group of the
/// one started before still has a process in it.
private final class WatchingLauncher: TerminalLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var started: [PTYSession] = []
    private var earlierAlive: [Bool] = []
    var sessions: [PTYSession] { lock.withLock { started } }
    var earlierGroupAliveAtStart: [Bool] { lock.withLock { earlierAlive } }

    func start(_ request: TerminalRequest) throws -> any TerminalSession {
        let alive = lock.withLock { started.last.map { killpg($0.processIdentifier, 0) == 0 } ?? false }
        let session = try PTYLauncher().start(request)
        lock.withLock {
            earlierAlive.append(alive)
            if let live = session as? PTYSession { started.append(live) }
        }
        return session
    }
}

/// One code per ask (spec 4.10, AC-41): a code may go before the CLI first
/// asks for it, and that first ask is not an ask again.
@Suite(.serialized, .timeLimit(.minutes(1))) final class LoginCodeOnceTests {
    let machine = FakeMachine()
    private var groups: [pid_t] = []

    deinit {
        for group in groups { killpg(group, SIGKILL) }
    }

    @Test(.holdsAThread) func theFirstAskWhileTheCodeIsStillBeingWrittenOpensNoSecondCode() async throws {
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        let terminal = PausedWriteTerminal()
        var environment = machine.environment
        environment.terminals = terminal
        let conversation = LoginConversation()
        let home = machine.home
        let run = Task { await CLILogin(environment: environment).run(.claude, home: home, conversation: conversation) }
        defer { terminal.gate.open(); run.cancel() }
        try await machine.waitUntil("the link") { conversation.progress.link != nil }
        var screen = LoginScreen(provider: .claude)
        let first = screen.paste("ab#xy", to: conversation)
        #expect(first)
        try await machine.waitUntil("the write under way") { terminal.gate.reached }
        try await Task.sleep(nanoseconds: 80_000_000)

        screen.progress = conversation.progress
        let second = screen.paste("ab#xy", to: conversation)
        terminal.gate.open()
        run.cancel()
        _ = try await machine.finish(run, "the login")

        #expect(!second)
        #expect(!conversation.progress.asksCodeAgain)
        #expect(terminal.written.count == 1)
    }

    /// The CLI on a live terminal shows the link, and asks for the code only
    /// after the first one was pasted.
    @Test func aCodePastedBeforeTheFirstAskReachesTheCLIOnce() async throws {
        let bin = machine.home + "/.local/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        echo $$ > cli.pid
        printf 'https://login.example/\\n'
        while [ ! -f show-first ]; do sleep 0.02; done
        printf '\\nPaste code here'
        while [ ! -f read-now ]; do sleep 0.02; done
        read -r first || exit 5
        n=1
        if [ -f expect-two ]; then
          read -r second || exit 6
          [ "$first" = "$second" ] && n=2
        fi
        printf '%s' "$n" > received-count
        exit 0
        """
        try Data(script.utf8).write(to: URL(fileURLWithPath: bin + "/claude"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/claude")
        var environment = machine.environment
        environment.terminals = PTYLauncher()
        environment.variables = ["HOME": machine.home, "PATH": "/usr/bin:/bin"]
        let conversation = LoginConversation()
        let home = machine.home
        let run = Task { await CLILogin(environment: environment).run(.claude, home: home, conversation: conversation) }
        defer { run.cancel() }
        try await machine.waitUntil("the link") { conversation.progress.link != nil }
        if let text = try? String(contentsOfFile: machine.home + "/cli.pid", encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            groups.append(pid)
        }
        var screen = LoginScreen(provider: .claude)
        let first = screen.paste("demo#test", to: conversation)
        #expect(first)
        func marker(_ name: String) throws { try Data().write(to: URL(fileURLWithPath: machine.home + "/" + name)) }
        try await Task.sleep(nanoseconds: 350_000_000)
        try marker("show-first")
        try await Task.sleep(nanoseconds: 350_000_000)

        screen.progress = conversation.progress
        let second = screen.paste("demo#test", to: conversation)
        if second { try marker("expect-two") }
        try marker("read-now")
        _ = try await machine.finish(run, "the CLI's end")

        #expect(!second)
        #expect((try? String(contentsOfFile: machine.home + "/received-count", encoding: .utf8)) == "1")
    }

    /// A code sent before the first ask: that ask, then a refusal and the ask
    /// again, and the next code goes once.
    @Test func afterTheFirstAskARefusalAndAskAgainLetsTheNextCodeGo() {
        let conversation = LoginConversation()
        conversation.received(Data("https://login.example/\r\n".utf8))
        #expect(conversation.send(code: "ab#xy") == .sent)
        #expect(conversation.takeInput() == Data("ab#xy\n".utf8))
        conversation.written()
        conversation.received(Data("\r\nPaste code here > ".utf8))
        #expect(!conversation.progress.asksCodeAgain)
        #expect(conversation.send(code: "ab#xy") == .waitingForAnswer)
        conversation.received(Data("ab#xy\r\nInvalid code.\r\nPaste code here > ".utf8))

        #expect(conversation.progress.asksCodeAgain)
        #expect(conversation.send(code: "cd#zw") == .sent)
        #expect(conversation.takeInput() == Data("cd#zw\n".utf8))
        #expect(conversation.takeInput() == nil)
    }

    /// A line break or control character at either end refuses the code as
    /// one inside does: only plain spaces come off the ends (spec 4.10).
    @Test(arguments: ["\nAb#S", "Ab#S\r\n", "\tAb#S", "Ab#S\u{2028}", "\n"])
    func aControlCharacterAtAnEndIsRefused(code: String) {
        let conversation = LoginConversation()
        var screen = LoginScreen(provider: .claude)
        screen.code = "old"
        let pasted = screen.paste(code, to: conversation)
        #expect(!pasted)
        #expect(conversation.takeInput() == nil)
        #expect(screen.code == "")
        #expect(screen.problem == LoginScreen.codeNotOneLine)
    }

    @Test func aCodeWithSpacesAroundGoesAsOneLine() {
        let conversation = LoginConversation()
        var screen = LoginScreen(provider: .claude)
        let pasted = screen.paste("  Qz9#St-_.2  ", to: conversation)
        #expect(pasted)
        #expect(conversation.takeInput() == Data("Qz9#St-_.2\n".utf8))
    }
}

/// The link (spec 4.10, AC-41): a hyperlink's URI is taken whole and as
/// written; its 8,192-byte limit counts the URI alone.
@Suite struct LoginLinkLimitTests {
    static let prefix = "https://first.example/?state="
    static let help = "https://help.example/"

    static func hyperlink(uriBytes: Int, params: String = "", last: String = "z") -> (String, String) {
        let uri = prefix + String(repeating: "a", count: uriBytes - prefix.utf8.count - last.utf8.count) + last
        return (uri, "\u{1B}]8;" + params + ";" + uri + "\u{07}Sign in\u{1B}]8;;\u{07}\r\n" + help + "\r\n")
    }

    @Test(arguments: [(8_192, ""), (8_160, "id=" + String(repeating: "x", count: 32)), (8_189, "")])
    func aHyperlinkURIUpToTheLimitIsTakenWhole(uriBytes: Int, params: String) {
        let (uri, output) = Self.hyperlink(uriBytes: uriBytes, params: params)
        var reader = LoginOutputReader()
        reader.read(Data(output.utf8))
        #expect(reader.link == uri)
    }

    @Test func aHyperlinkKeepsTheDotItEndsWith() {
        let (uri, output) = Self.hyperlink(uriBytes: 40, last: ".")
        var reader = LoginOutputReader()
        reader.read(Data(output.utf8))
        #expect(reader.link == uri)
    }

    @Test func aHyperlinkURIOverTheLimitIsSkipped() {
        let (_, output) = Self.hyperlink(uriBytes: 8_193)
        var reader = LoginOutputReader()
        reader.read(Data(output.utf8))
        #expect(reader.link == Self.help)
    }
}

/// The X (spec 4.10, AC-30, AC-41): it ends the login wherever it comes.
@Suite(.serialized, .timeLimit(.minutes(1))) final class LoginCancelTests {
    let machine = FakeMachine()
    private var groups: [pid_t] = []

    deinit {
        for group in groups { killpg(group, SIGKILL) }
    }

    /// Codex's CLI drops the folder's login as soon as it starts.
    @Test func theXBeforeTheCLIStartsStartsNothing() async throws {
        machine.installCommand("codex", in: "/opt/homebrew/bin")
        let terminal = FakeLoginTerminal(clock: machine.clock)
        terminal.hangs = true
        var environment = machine.environment
        environment.terminals = terminal
        let home = machine.home + "/.codex-work"
        let login = CLILogin(environment: environment)
        let run = Task { () async -> CLILoginOutcome in
            withUnsafeCurrentTask { $0?.cancel() }
            return await login.run(.codex, home: home)
        }
        let outcome = try await machine.finish(run, "the login")

        #expect(outcome == .cancelled)
        #expect(terminal.requests.isEmpty)
    }

    /// The CLI is done and its login is being looked for: the X does not wait
    /// for the Keychain.
    @Test(.holdsAThread) func theXWhileTheLoginIsLookedForReturnsBeforeTheLookup() async throws {
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        let keychain = KeychainThatActsFirst(machine.keychain)
        let gate = Gate()
        defer { gate.open() }
        keychain.beforeNextRead { gate.hold() }
        var environment = machine.environment
        environment.keychain = keychain
        let terminal = FakeLoginTerminal(clock: machine.clock)
        environment.terminals = terminal
        let home = machine.home + "/.claude"
        let run = Task { await CLILogin(environment: environment).run(.claude, home: home) }
        try await machine.waitUntil("the lookup") { gate.reached }
        #expect(terminal.sessions.first?.stops == 1)

        run.cancel()
        let ended = Box<CLILoginOutcome>()
        Task { ended.set(await run.value) }
        for _ in 0..<250 where ended.value == nil { try await Task.sleep(nanoseconds: 2_000_000) }

        #expect(ended.value == .cancelled)
        gate.open()
    }

    /// A cancelled login ends its CLI's group behind the screen; a new login in
    /// the same folder starts its CLI only once that group is empty.
    @Test func aNewLoginInTheSameFolderStartsOnceTheLastGroupIsGone() async throws {
        let bin = machine.home + "/.local/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        trap '' TERM
        printf 'https://login.example/\\n'
        while :; do sleep 0.05; done
        """
        try Data(script.utf8).write(to: URL(fileURLWithPath: bin + "/claude"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/claude")
        let launcher = WatchingLauncher()
        var environment = machine.environment
        environment.terminals = launcher
        environment.variables = ["HOME": machine.home, "PATH": "/usr/bin:/bin"]
        let login = CLILogin(environment: environment)
        let home = machine.home + "/.claude-2"
        let first = LoginConversation()
        let firstRun = Task { await login.run(.claude, home: home, conversation: first) }
        try await machine.waitUntil("the first link") { first.progress.link != nil }
        let firstGroup = try #require(launcher.sessions.first?.processIdentifier)
        groups.append(firstGroup)
        #expect(LiveGroups.shared.contains(firstGroup))

        firstRun.cancel()
        let second = LoginConversation()
        let secondRun = Task { await login.run(.claude, home: home, conversation: second) }
        defer { secondRun.cancel() }
        let firstOutcome = await firstRun.value
        for _ in 0..<500 where second.progress.link == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        if let secondGroup = launcher.sessions.dropFirst().first?.processIdentifier { groups.append(secondGroup) }

        #expect(firstOutcome == .cancelled)
        #expect(killpg(firstGroup, 0) != 0)
        #expect(!LiveGroups.shared.contains(firstGroup))
        #expect(launcher.earlierGroupAliveAtStart == [false, false])
        secondRun.cancel()
        #expect(await secondRun.value == .cancelled)
    }
}
