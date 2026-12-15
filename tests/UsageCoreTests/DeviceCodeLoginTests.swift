import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The sample output is built from the format string of `device_code_prompt`
/// in openai/codex rust-v0.172.0 (codex-rs/login/src/device_code_auth.rs) and
/// the error texts beside it. The real CLI's output, its error prefix in
/// particular, may differ: that is checked on a real login (B3).
enum DeviceCodeSample {
    static let link = "https://auth.openai.com/codex/device"
    static let code = "ABCD-EFGH"
    static let output = "\r\nWelcome to Codex [v\u{1b}[90m0.172.0\u{1b}[0m]\r\n\u{1b}[90mOpenAI's command-line coding agent\u{1b}[0m\r\n"
        + "\r\nFollow these steps to sign in with ChatGPT using device code authorization:\r\n"
        + "\r\n1. Open this link in your browser and sign in to your account\r\n   \u{1b}[94m\(link)\u{1b}[0m\r\n"
        + "\r\n2. Enter this one-time code \u{1b}[90m(expires in 15 minutes)\u{1b}[0m\r\n   \u{1b}[94m\(code)\u{1b}[0m\r\n"
        + "\r\n\u{1b}[90mContinue only if you started this login in Codex. If a website or another person gave you this code, cancel.\u{1b}[0m\r\n\r\n"
    static let notEnabled = "Error logging in with device code: device code login is not enabled for this Codex server. Use the browser login or verify the server URL.\r\n"
    static let timedOut = "Error logging in with device code: device auth timed out after 15 minutes\r\n"
}

@Suite struct DeviceCodeReadTests {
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
    func theAddressAndTheCodeAreReadOutOfTheColoursInAnyPieces(size: Int) {
        let reader = read(DeviceCodeSample.output, inPiecesOf: size)
        #expect(reader.link == DeviceCodeSample.link)
        #expect(reader.deviceCode == DeviceCodeSample.code)
        #expect(!reader.deviceCodeRefused)
    }

    @Test func theCodeIsTheFirstLineWithTextAfterTheHeading() {
        let reader = read("2. Enter this one-time code (expires in 15 minutes)\n\n   \n  WXYZ-1234  \nNEXT-LINE\n", inPiecesOf: 5)
        #expect(reader.deviceCode == "WXYZ-1234")
    }

    @Test(arguments: ["AB CD", "AB#CD", "\u{00C5}BCD", String(repeating: "A", count: 33)])
    func aLineThatIsNoCodeGivesNoCode(line: String) {
        let reader = read("2. Enter this one-time code (expires in 15 minutes)\n   \(line)\nABCD-EFGH\n", inPiecesOf: 3)
        #expect(reader.deviceCode == nil)
    }

    @Test(arguments: [1, 4, 100_000])
    func aLineIsJudgedToItsEndPastAnyBlanks(size: Int) {
        let blanks = String(repeating: " ", count: 30)
        let bad = read("2. Enter this one-time code (expires in 15 minutes)\n   ABCD-EFGH\(blanks)#\nWXYZ-1234\n", inPiecesOf: size)
        let padded = read("2. Enter this one-time code (expires in 15 minutes)\n   ABCD-EFGH\(blanks)\(blanks)\r\n", inPiecesOf: size)
        #expect(bad.deviceCode == nil)
        #expect(padded.deviceCode == "ABCD-EFGH")
    }

    @Test func noCodeBeforeItsLineEnds() {
        let reader = read("2. Enter this one-time code (expires in 15 minutes)\n   ABCD-EF", inPiecesOf: 4)
        #expect(reader.deviceCode == nil)
    }

    @Test(arguments: [1, 9, 100_000])
    func aServerWithoutDeviceCodesIsSeen(size: Int) {
        let reader = read(DeviceCodeSample.notEnabled, inPiecesOf: size)
        #expect(reader.deviceCodeRefused)
        #expect(!reader.deviceCodeTimedOut)
        #expect(reader.deviceCode == nil)
    }

    @Test(arguments: [1, 100_000])
    func theCLIsOwnTimeLimitIsSeen(size: Int) {
        let reader = read(DeviceCodeSample.output + DeviceCodeSample.timedOut, inPiecesOf: size)
        #expect(reader.deviceCodeTimedOut)
        #expect(!reader.deviceCodeRefused)
    }

    @Test func failuresAreToldApart() {
        let refused = LoginProgress(deviceCodeRefused: true)
        let late = LoginProgress(deviceCodeTimedOut: true)
        #expect(CLILogin.failure(status: 1, progress: refused, method: .deviceCode) == LoginScreen.deviceCodeUnavailable)
        #expect(CLILogin.failure(status: 1, progress: late, method: .deviceCode) == CLILogin.timedOut)
        #expect(CLILogin.failure(status: 1, progress: LoginProgress(), method: .deviceCode) == "로그인하지 못했어요 (종료 코드 1)")
        #expect(CLILogin.failure(status: nil, progress: refused, method: .browser) == "로그인하지 못했어요")
    }
}

@Suite struct DeviceCodeScreenTests {
    @Test func onlyCodexOffersTheDeviceCode() {
        #expect(LoginScreen(provider: .codex).hasDeviceCodeOption)
        #expect(!LoginScreen(provider: .claude).hasDeviceCodeOption)
        #expect(!LoginScreen(provider: .claude, title: "기본 다시 로그인").hasDeviceCodeOption)
    }

    @Test func aDeviceCodeRunShowsTheAddressAndTheCode() {
        var screen = LoginScreen(provider: .codex)
        screen.begin(method: .deviceCode)
        #expect(screen.method == .deviceCode)
        #expect(screen.deviceCode == nil)
        #expect(!screen.canUseLink)
        screen.progress = LoginProgress(link: DeviceCodeSample.link, deviceCode: DeviceCodeSample.code)
        #expect(screen.deviceCode == DeviceCodeSample.code)
        #expect(screen.link == DeviceCodeSample.link)
        #expect(screen.canUseLink)
        #expect(!screen.hasCodeField)
    }

    @Test func aBrowserRunShowsNoDeviceCode() {
        var screen = LoginScreen(provider: .codex)
        screen.begin(method: .deviceCode)
        screen.progress = LoginProgress(link: DeviceCodeSample.link, deviceCode: DeviceCodeSample.code)
        screen.begin(method: .browser)
        #expect(screen.method == .browser)
        #expect(screen.deviceCode == nil)
        #expect(screen.link == nil)
    }

    @Test func aRefusedDeviceCodeLeavesOnlyTheBrowser() {
        var screen = LoginScreen(provider: .codex)
        screen.begin(method: .deviceCode)
        screen.progress = LoginProgress(deviceCodeRefused: true)
        #expect(screen.deviceCodeUnavailable)
        screen.begin(method: .browser)
        #expect(!screen.deviceCodeUnavailable)
    }

    @Test func theDeviceCodeRunsCodexWithDeviceAuth() {
        let machine = FakeMachine()
        let login = CLILogin(environment: machine.environment)
        let home = machine.path(".codex-2")
        let device = login.request(.codex, home: home, command: "/bin/codex", method: .deviceCode)
        #expect(device.arguments == ["login", "--device-auth"])
        #expect(device.environment["CODEX_HOME"] == home)
        #expect(login.request(.codex, home: home, command: "/bin/codex").arguments == ["login"])
        #expect(login.request(.claude, home: machine.path(".claude-2"), command: "/bin/claude", method: .deviceCode).arguments == ["auth", "login"])
    }
}

/// Records when each CLI starts and stops, to see that a CLI in a folder
/// starts only after the one before it there has ended.
final class OrderedLoginTerminal: TerminalLauncher, @unchecked Sendable {
    final class Session: TerminalSession, TerminalExitStatus, @unchecked Sendable {
        let owner: OrderedLoginTerminal
        let index: Int
        init(owner: OrderedLoginTerminal, index: Int) {
            self.owner = owner
            self.index = index
        }
        func read(waiting seconds: Double) async -> TerminalRead {
            if owner.isStopped(index) { return .exited }
            try? await Task.sleep(nanoseconds: 2_000_000)
            return .quiet
        }
        func write(_ data: Data) async {}
        func stop(grace: Double) async -> Bool {
            // A group that takes a while to end, as a real one may. Not
            // Task.sleep: the stop runs in the cancelled login's task, where
            // that returns at once.
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { done.resume() }
            }
            owner.stopped(index)
            return true
        }
        func exitStatus(within seconds: Double) async -> Int32? { nil }
    }

    private let lock = NSLock()
    private var events: [String] = []
    private var started: [TerminalRequest] = []
    private var stops: Set<Int> = []
    private var live = 0
    private var mostLive = 0

    var log: [String] { lock.withLock { events } }
    var requests: [TerminalRequest] { lock.withLock { started } }
    var mostAtOnce: Int { lock.withLock { mostLive } }

    func start(_ request: TerminalRequest) throws -> any TerminalSession {
        lock.withLock {
            started.append(request)
            events.append("start " + request.arguments.joined(separator: " "))
            live += 1
            mostLive = max(mostLive, live)
            return Session(owner: self, index: started.count - 1)
        }
    }

    func isStopped(_ index: Int) -> Bool { lock.withLock { stops.contains(index) } }

    func stopped(_ index: Int) {
        lock.withLock {
            guard stops.insert(index).inserted else { return }
            live -= 1
            events.append("stop \(index)")
        }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct DeviceCodeSwitchTests {
    let machine = FakeMachine()

    func login(_ terminal: OrderedLoginTerminal) -> CLILogin {
        machine.installCommand("codex", in: machine.home + "/.local/bin")
        var environment = machine.environment
        environment.terminals = terminal
        return CLILogin(environment: environment)
    }

    @Test func switchingToTheDeviceCodeStartsItOnceAfterTheBrowserGroupEnds() async throws {
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal)
        let home = machine.path(".codex-2")
        let browser = Task { await cli.run(.codex, home: home) }
        try await machine.waitUntil("the browser CLI") { terminal.requests.count == 1 }

        browser.cancel()
        let device = Task { await cli.run(.codex, home: home, method: .deviceCode) }
        try await machine.waitUntil("the device CLI") { terminal.requests.count == 2 }
        device.cancel()
        _ = await browser.value
        _ = await device.value

        #expect(terminal.log == ["start login", "stop 0", "start login --device-auth", "stop 1"])
        #expect(terminal.mostAtOnce == 1)
    }

    @Test func switchingBackAndForthRunsOneCLIAtATime() async throws {
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal)
        let home = machine.path(".codex-2")
        var runs: [Task<CLILoginOutcome, Never>] = []
        for method in [LoginMethod.browser, .deviceCode, .browser, .deviceCode] {
            runs.last?.cancel()
            runs.append(Task { await cli.run(.codex, home: home, method: method) })
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await machine.waitUntil("the last CLI") { terminal.log.last == "start login --device-auth" }
        runs.last?.cancel()
        for run in runs { _ = await run.value }

        #expect(terminal.mostAtOnce == 1)
        #expect(terminal.requests.last?.arguments == ["login", "--device-auth"])
    }

    @Test func aReloginScreenStartsNothingUntilAButtonIsPressed() async throws {
        let terminal = OrderedLoginTerminal()
        let cli = login(terminal)
        let account = AccountSnapshot(provider: .codex, home: machine.path(".codex-work"), name: "codex-work", isDefault: false)
        let sheet = AddAccountScreens.relogin(account, homeDirectory: machine.home, commandFound: cli.findCommand(.codex) != nil)
        let screen = LoginScreen(provider: .codex, title: sheet.title)
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(screen.hasDeviceCodeOption)
        #expect(sheet.phase != .running)
        #expect(terminal.requests.isEmpty)
    }
}

/// `codex login --device-auth` on a live pseudo-terminal, a shell script
/// printing the sample output.
@Suite(.serialized, .timeLimit(.minutes(1))) final class DeviceCodePTYTests {
    let machine = FakeMachine()
    private var pids: [pid_t] = []

    deinit {
        for pid in pids { killpg(pid, SIGKILL) }
    }

    func environment(_ body: String) throws -> Environment {
        let bin = machine.home + "/.local/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try Data(DeviceCodeSample.output.replacingOccurrences(of: "\r\n", with: "\n").utf8).write(to: URL(fileURLWithPath: machine.home + "/sample.txt"))
        try Data(DeviceCodeSample.notEnabled.replacingOccurrences(of: "\r\n", with: "\n").utf8).write(to: URL(fileURLWithPath: machine.home + "/refused.txt"))
        let script = "#!/bin/sh\necho $$ > '\(machine.home)/cli.pid'\necho \"$*\" > '\(machine.home)/args.txt'\n" + body + "\n"
        try Data(script.utf8).write(to: URL(fileURLWithPath: bin + "/codex"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/codex")
        var environment = machine.environment
        environment.terminals = PTYLauncher()
        environment.variables = ["PATH": "/usr/bin:/bin", "HOME": machine.home]
        return environment
    }

    func remember() {
        if let text = try? String(contentsOfFile: machine.home + "/cli.pid", encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            pids.append(pid)
        }
    }

    @Test func theCodeAndAddressReachTheScreenAndNeverTheLog() async throws {
        let environment = try environment("""
        [ "$1 $2" = "login --device-auth" ] || exit 9
        cat '\(machine.home)/sample.txt'
        while [ ! -f '\(machine.home)/approved' ]; do sleep 0.05; done
        printf '{"tokens":{"access_token":"a"}}' > "$CODEX_HOME/auth.json"
        echo 'Successfully logged in'
        exit 0
        """)
        machine.makeFolder(".codex-2")
        let home = machine.path(".codex-2")
        let conversation = LoginConversation()
        let run = Task { await CLILogin(environment: environment).run(.codex, home: home, method: .deviceCode, conversation: conversation) }

        try await machine.waitUntil("the code") { conversation.progress.deviceCode != nil }
        #expect(conversation.progress.deviceCode == DeviceCodeSample.code)
        #expect(conversation.progress.link == DeviceCodeSample.link)
        FileManager.default.createFile(atPath: machine.home + "/approved", contents: Data())
        let outcome = try await machine.finish(run, "the login")
        remember()

        #expect(outcome == .loggedIn)
        #expect(!machine.log.text.contains(DeviceCodeSample.code))
        #expect(!machine.log.text.contains("codex/device"))
    }

    @Test func aServerWithoutDeviceCodesSaysSo() async throws {
        let environment = try environment("""
        cat '\(machine.home)/refused.txt' >&2
        exit 1
        """)
        machine.makeFolder(".codex-2")
        let conversation = LoginConversation()
        let outcome = await CLILogin(environment: environment).run(.codex, home: machine.path(".codex-2"), method: .deviceCode, conversation: conversation)
        remember()

        #expect(outcome == .failed(LoginScreen.deviceCodeUnavailable))
        #expect(LoginScreen.deviceCodeUnavailable == "이 계정은 기기 코드 로그인을 쓸 수 없어요. 브라우저로 로그인해 주세요.")
    }
}
