import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The login screen's reading of the CLI's terminal (spec 4.10, AC-41): the
/// first https link out of colour codes and OSC 8 hyperlinks, a code sent once
/// as one line, and the CLI asking for the code again.
@Suite struct LoginOutputTests {
    static let claudeLink = "https://claude.ai/oauth/authorize?code=true&client_id=9d1c250a&response_type=code&redirect_uri=https%3A%2F%2Fplatform.claude.com%2Foauth%2Fcode%2Fcallback&state=s7Q"
    static let codexLink = "https://auth.openai.com/oauth/authorize?response_type=code&client_id=app_EMoa&redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback&state=k2"

    /// `claude auth login` on a terminal: the link inside an OSC 8 hyperlink
    /// and colour codes, then the prompt.
    static let claudeOutput = "Opening browser to sign in…\r\nIf the browser didn't open, visit:\r\n"
        + "\u{1B}[2m\u{1B}]8;;" + claudeLink + "\u{07}\u{1B}[36m" + claudeLink + "\u{1B}[39m\u{1B}]8;;\u{07}\u{1B}[22m\r\n"
        + "Paste code here if prompted > "

    /// `codex login` writes to stderr: a localhost http line before the link.
    static let codexOutput = "Starting local login server on http://localhost:1455.\r\n"
        + "If your browser did not open, navigate to this URL to authenticate:\r\n\r\n"
        + codexLink + "\r\n\r\n"
        + "On a remote or headless machine? Use `codex login --device-auth` instead.\r\n"

    func read(_ text: String, inPiecesOf size: Int) -> LoginOutputReader {
        var reader = LoginOutputReader()
        let bytes = Array(text.utf8)
        var start = 0
        while start < bytes.count {
            let end = min(start + size, bytes.count)
            reader.read(Data(bytes[start..<end]))
            start = end
        }
        return reader
    }

    @Test(arguments: [1, 2, 3, 7, 64, 100_000])
    func theClaudeLinkIsReadOutOfItsHyperlinkAndColoursInAnyPieces(size: Int) {
        #expect(read(Self.claudeOutput, inPiecesOf: size).link == Self.claudeLink)
    }

    @Test(arguments: [1, 5, 100_000])
    func theCodexLinkIsTheHttpsOneNotTheLocalServer(size: Int) {
        #expect(read(Self.codexOutput, inPiecesOf: size).link == Self.codexLink)
    }

    @Test func aLinkCutOffMidwayIsNotReadUntilItEnds() {
        var reader = LoginOutputReader()
        reader.read(Data("visit:\r\nhttps://claude.ai/oauth/auth".utf8))
        #expect(reader.link == nil)
        reader.read(Data("orize?x=1\r\n".utf8))
        #expect(reader.link == "https://claude.ai/oauth/authorize?x=1")
    }

    @Test func onlyAnHttpsLinkIsTaken() {
        #expect(read("go to http://example.com/login\r\n", inPiecesOf: 100).link == nil)
        #expect(read("\u{1B}]8;;http://example.com/x\u{07}here\u{1B}]8;;\u{07}\r\n", inPiecesOf: 100).link == nil)
        #expect(read("https:// \r\n", inPiecesOf: 100).link == nil)
    }

    @Test func aHyperlinkEndedWithTheStringTerminatorIsRead() {
        let text = "\u{1B}]8;;https://a.example/x\u{1B}\\sign in\u{1B}]8;;\u{1B}\\\r\n"
        #expect(read(text, inPiecesOf: 1).link == "https://a.example/x")
    }

    // Given by hand: 2 MB through the reader keeps a thread busy for seconds
    // in a debug build, with no wait for HoldsAThread.check to see.
    @Test(.holdsAThread) func endlessOutputWithoutALinkKeepsTheReaderSmall() {
        var reader = LoginOutputReader()
        for _ in 0..<2000 { reader.read(Data(String(repeating: "x", count: 1000).utf8)) }
        #expect(reader.bufferedBytes <= LoginOutputReader.linkLimit)
        reader.read(Data(" https://late.example/ok\r\n".utf8))
        #expect(reader.link == "https://late.example/ok")
    }

    @Test func theCodeEchoedBackIsNotAnAskForItAgain() {
        var reader = read(Self.claudeOutput, inPiecesOf: 100_000)
        reader.codeSent()
        // A terminal echoes the line typed; a line editor may redraw the prompt
        // with it before the line ends.
        reader.read(Data("\r\u{1B}[2KPaste code here if prompted > abc#xyz\r\n".utf8))
        reader.read(Data("Signing in…\r\n".utf8))
        #expect(!reader.asksCodeAgain)
    }

    @Test func thePromptAgainAfterTheAnswerIsAnAskForTheCodeAgain() {
        var reader = read(Self.claudeOutput, inPiecesOf: 100_000)
        #expect(!reader.asksCodeAgain)
        reader.codeSent()
        reader.read(Data("abcxyz\r\nInvalid code. Paste the full code shown.\r\nPaste code ".utf8))
        #expect(!reader.asksCodeAgain)
        reader.read(Data("here if prompted > ".utf8))
        #expect(reader.asksCodeAgain)

        reader.codeSent()
        #expect(!reader.asksCodeAgain)
    }

    /// The first whole link in the order written, plain or in a hyperlink,
    /// whatever the size of the pieces the terminal hands over.
    @Test(arguments: [1, 7, 64, 65_536])
    func theFirstLinkWrittenIsTakenInPiecesOfAnySize(size: Int) {
        let first = "https://one.example/signin"
        let later = "https://two.example/help"
        let plainThenHyperlink = first + "\r\n\u{1B}]8;;" + later + "\u{07}help\u{1B}]8;;\u{07}\r\n"
        #expect(read(plainThenHyperlink, inPiecesOf: size).link == first)
        let hyperlinkThenPlain = "\u{1B}]8;;" + first + "\u{07}sign in\u{1B}]8;;\u{07}\r\n" + later + "\r\n"
        #expect(read(hyperlinkThenPlain, inPiecesOf: size).link == first)
        // A hyperlink inside an unfinished plain one comes after it: it is
        // taken only once the plain one turns out not to be a link.
        let brokenPlain = "https://\u{1B}]8;;" + later + "\u{07}\u{1B}]8;;\u{07} \r\n"
        #expect(read(brokenPlain, inPiecesOf: size).link == later)
        let hyperlinkInsidePlain = first + "\u{1B}]8;;" + later + "\u{07}\u{1B}]8;;\u{07}\r\n"
        #expect(read(hyperlinkInsidePlain, inPiecesOf: size).link == first)
    }

    @Test(arguments: [256, 65_536])
    func aLinkFollowedByLongOutputIsKept(size: Int) {
        let first = "https://one.example/signin"
        #expect(read(first + "\r\n" + String(repeating: " ", count: 16_500), inPiecesOf: size).link == first)
    }

    /// A link too long to keep whole is not taken, not even its front; the
    /// next whole one is.
    @Test(arguments: [1_000, 65_536])
    func aLinkTooLongToKeepIsSkipped(size: Int) {
        let long = "https://one.example/signin?x=" + String(repeating: "q", count: LoginOutputReader.linkLimit)
        let next = "https://two.example/ok"
        #expect(read("\u{1B}]8;;" + long + "\u{07}help\u{1B}]8;;\u{07}\r\n", inPiecesOf: size).link == nil)
        #expect(read("\u{1B}]8;;" + long + "\u{07}help\u{1B}]8;;\u{07}\r\n" + next + "\r\n", inPiecesOf: size).link == next)
        #expect(read(long + "\r\n" + next + "\r\n", inPiecesOf: size).link == next)
    }

    @Test(arguments: [1, 65_536])
    func anAskAgainFollowedByLongOutputIsSeen(size: Int) {
        var reader = read(Self.claudeOutput, inPiecesOf: 100_000)
        reader.codeSent()
        let bytes = Array(("abcxyz\r\nPaste code here if prompted > " + String(repeating: " ", count: 20_000)).utf8)
        var start = 0
        while start < bytes.count {
            reader.read(Data(bytes[start..<min(start + size, bytes.count)]))
            start += size
        }
        #expect(reader.asksCodeAgain)
    }

    @Test func aLinkInTheEchoedCodeIsNotTheLoginLink() {
        var reader = LoginOutputReader()
        reader.read(Data("Paste code here > ".utf8))
        reader.codeSent()
        reader.read(Data("https://platform.claude.com/oauth/code/callback?code=secret\r\n".utf8))
        #expect(reader.link == nil)
    }
}

/// The login screen (spec 4.10, AC-41).
@Suite struct LoginScreenTests {
    @Test func theLinkButtonsAreOffUntilALinkIsRead() {
        var screen = LoginScreen(provider: .claude)
        #expect(!screen.canUseLink)
        screen.progress = LoginProgress(link: LoginOutputTests.claudeLink)
        #expect(screen.canUseLink)
        #expect(screen.link == LoginOutputTests.claudeLink)
    }

    @Test func onlyClaudeHasACodeField() {
        #expect(LoginScreen(provider: .claude).hasCodeField)
        #expect(!LoginScreen(provider: .codex).hasCodeField)
        #expect(LoginScreen(provider: .claude).title == "Claude에 로그인")
        #expect(LoginScreen(provider: .codex).title == "Codex에 로그인")
        #expect(LoginScreen(provider: .codex, title: "codex-work 다시 로그인").title == "codex-work 다시 로그인")
    }

    @Test func aCodeIsSentTrimmedWithOneNewlineAndTheFieldEmpties() {
        let conversation = LoginConversation()
        var screen = LoginScreen(provider: .claude)
        screen.code = "  abc#xyz "

        let sent = screen.sendCode(to: conversation)

        #expect(sent)
        #expect(screen.code == "")
        #expect(conversation.takeInput() == Data("abc#xyz\n".utf8))
        #expect(conversation.takeInput() == nil)
    }

    @Test func aBlankCodeOrACodexScreenSendsNothing() {
        let conversation = LoginConversation()
        var screen = LoginScreen(provider: .claude)
        screen.code = "   "
        let blank = screen.sendCode(to: conversation)
        #expect(!blank)
        var codex = LoginScreen(provider: .codex)
        codex.code = "abc#xyz"
        let fromCodex = codex.sendCode(to: conversation)
        #expect(!fromCodex)
        #expect(conversation.takeInput() == nil)
    }

    /// One code at a time: pressing "붙여넣기" again, or Return after it,
    /// sends nothing until the CLI asks again (spec 4.10).
    @Test func aSecondCodeWaitsUntilTheCLIAsksAgain() throws {
        let conversation = LoginConversation()
        conversation.received(Data(LoginOutputTests.claudeOutput.utf8))
        var screen = LoginScreen(provider: .claude)
        let first = screen.paste(" ab#xy ", to: conversation)
        #expect(first)
        screen.progress = conversation.progress
        #expect(!screen.canSendCode)
        let again = screen.paste(" ab#xy ", to: conversation)
        #expect(!again)
        #expect(screen.code == "")
        let returned = screen.sendCode(to: conversation)
        #expect(!returned)
        #expect(conversation.takeInput() == Data("ab#xy\n".utf8))
        #expect(conversation.takeInput() == nil)
        conversation.written()

        // Written but not answered: still one.
        screen.code = "ab#xy"
        let typed = screen.sendCode(to: conversation)
        #expect(!typed)
        conversation.received(Data("ab#xy\r\n".utf8))
        #expect(conversation.takeInput() == nil)
        #expect(conversation.progress.waitsForAnswer)

        conversation.received(Data("Invalid code.\r\nPaste code here if prompted > ".utf8))
        screen.progress = conversation.progress
        #expect(screen.canSendCode)
        let next = screen.paste("cd#zw", to: conversation)
        #expect(next)
        #expect(conversation.takeInput() == Data("cd#zw\n".utf8))
    }

    /// The CLI reads one line: a code with a line break or another control
    /// character inside is not sent, and the screen says why.
    @Test(arguments: ["abc#xyz\nPaste code here", "abc\r#xyz", "abc#x\u{03}yz", "abc#\u{2028}xyz"])
    func aCodeOfMoreThanOneLineIsNotSent(code: String) {
        let conversation = LoginConversation()
        var screen = LoginScreen(provider: .claude)
        let pasted = screen.paste(code, to: conversation)
        #expect(!pasted)
        #expect(screen.code == "")
        #expect(screen.problem == LoginScreen.codeNotOneLine)
        #expect(conversation.takeInput() == nil)
        #expect(conversation.canSend)
        let oneLine = screen.paste("abc#xyz", to: conversation)
        #expect(oneLine)
        #expect(screen.problem == nil)
        #expect(conversation.takeInput() == Data("abc#xyz\n".utf8))
    }

    @Test func anAskForTheCodeAgainIsSaidOnTheScreen() {
        var screen = LoginScreen(provider: .claude)
        #expect(screen.problem == nil)
        screen.progress = LoginProgress(link: "https://a.example/x", asksCodeAgain: true)
        #expect(screen.problem == "코드를 받지 못했어요. 브라우저에 나온 코드를 그대로 붙여넣어 주세요.")
    }
}

/// "다시 로그인" waits for its button: Codex's CLI drops the folder's login as
/// soon as it starts (spec 4.10).
@Suite struct ReloginStartTests {
    @Test func theReloginScreenOpensReadyAndNotRunning() {
        let account = AccountSnapshot(provider: .codex, home: "/h/.codex-work", name: "codex-work", isDefault: false)
        let sheet = AddAccountScreens.relogin(account, homeDirectory: "/h", commandFound: true)
        #expect(sheet.phase == .editing)
        #expect(sheet.canLogIn)
        #expect(sheet.title == "codex-work 다시 로그인")
        #expect(AddAccountSheet.logInTitle == "브라우저로 로그인")
        #expect(AddAccountScreens.nameTitle(.claude) == "Claude 계정 추가")
        #expect(AddAccountScreens.nameTitle(.codex) == "Codex 계정 추가")
    }
}

/// The CLI on a live pseudo-terminal, a shell script standing in for `claude`:
/// it prints the sample output, reads one line, asks again for a line without
/// "#", and logs in with one that has it.
@Suite(.serialized, .timeLimit(.minutes(1))) final class LoginConversationPTYTests {
    let machine = FakeMachine()
    private var pids: [pid_t] = []

    deinit {
        for pid in pids { killpg(pid, SIGKILL) }
    }

    func environment() throws -> Environment {
        let bin = machine.home + "/.local/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        let sample = LoginOutputTests.claudeOutput.replacingOccurrences(of: "\r\n", with: "\n")
        try Data(sample.utf8).write(to: URL(fileURLWithPath: machine.home + "/sample.txt"))
        let script = """
        #!/bin/sh
        echo $$ > '\(machine.home)/cli.pid'
        cat '\(machine.home)/sample.txt'
        while :; do
          IFS= read -r line || exit 4
          printf '%s\\n' "$line" >> '\(machine.home)/received.txt'
          case "$line" in
            *#*) printf '{"claudeAiOauth":{"accessToken":"t","refreshToken":"r","expiresAt":4000000000000}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"; echo 'Login successful.'; exit 0 ;;
            *) echo 'Invalid code.' >&2; printf 'Paste code here if prompted > ' ;;
          esac
        done
        """
        try Data(script.utf8).write(to: URL(fileURLWithPath: bin + "/claude"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/claude")
        var environment = machine.environment
        environment.terminals = PTYLauncher()
        environment.variables = ["PATH": "/usr/bin:/bin", "HOME": machine.home]
        return environment
    }

    func received() -> String {
        (try? String(contentsOfFile: machine.home + "/received.txt", encoding: .utf8)) ?? ""
    }

    @Test func aCodeReachesTheCLIOnceAndNeverTheLog() async throws {
        let environment = try environment()
        machine.makeFolder(".claude-2")
        let conversation = LoginConversation()
        let home = machine.path(".claude-2")
        let run = Task { await CLILogin(environment: environment).run(.claude, home: home, conversation: conversation) }

        try await machine.waitUntil("the link") { conversation.progress.link != nil }
        #expect(conversation.progress.link == LoginOutputTests.claudeLink)
        var screen = LoginScreen(provider: .claude)
        screen.code = "abcxyz"
        let first = screen.sendCode(to: conversation)
        #expect(first)
        try await machine.waitUntil("the ask again") { conversation.progress.asksCodeAgain }
        #expect(received() == "abcxyz\n")

        screen.code = " abc#xyz "
        let second = screen.sendCode(to: conversation)
        #expect(second)
        let outcome = try await machine.finish(run, "the login")

        #expect(outcome == .loggedIn)
        #expect(received() == "abcxyz\nabc#xyz\n")
        #expect(!conversation.progress.asksCodeAgain)
        #expect(!machine.log.text.contains("abc"))
        if let text = try? String(contentsOfFile: machine.home + "/cli.pid", encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            pids.append(pid)
        }
    }

    @Test func cancellingTheLoginEndsTheCLIAndLeavesTheFolder() async throws {
        let environment = try environment()
        machine.makeFolder(".claude-2")
        let conversation = LoginConversation()
        let home = machine.path(".claude-2")
        let run = Task { await CLILogin(environment: environment).run(.claude, home: home, conversation: conversation) }
        try await machine.waitUntil("the link") { conversation.progress.link != nil }
        let text = try String(contentsOfFile: machine.home + "/cli.pid", encoding: .utf8)
        let pid = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        pids.append(pid)

        run.cancel()
        let outcome = try await machine.finish(run, "the cancel")

        #expect(outcome == .cancelled)
        #expect(kill(pid, 0) != 0)
        #expect(FileManager.default.fileExists(atPath: machine.path(".claude-2")))
    }
}

/// The name screen's first name (spec 4.10): the first number from 2 up whose
/// folder is not there and is no listed Account's folder name.
@Suite struct NextFreeNameTests {
    let machine = FakeMachine()

    func account(_ provider: Provider, _ home: String) -> AccountSnapshot {
        AccountSnapshot(provider: provider, home: home, name: (home as NSString).lastPathComponent, isDefault: false)
    }

    @Test func twoWhenNothingIsThere() {
        #expect(AccountCreation(environment: machine.environment).nextFreeName(.claude, accounts: []) == "2")
        #expect(AccountCreation(environment: machine.environment).nextFreeName(.codex, accounts: []) == "2")
    }

    @Test func folderNamesTakenOnDiskOrInTheListAreSkipped() {
        machine.makeFolder(".claude-2")
        machine.link(".claude-3", to: machine.home + "/nowhere")
        let listed = [account(.claude, "/Volumes/backup/.claude-4")]
        #expect(AccountCreation(environment: machine.environment).nextFreeName(.claude, accounts: listed) == "5")
        #expect(AccountCreation(environment: machine.environment).nextFreeName(.codex, accounts: listed) == "2")
    }
}
