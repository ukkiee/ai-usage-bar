import Foundation
import Testing
@testable import UsageCore

/// Logging in with the Provider's own CLI (spec 4.10, AC-28, AC-30): the
/// command, arguments and environment it starts with, and what counts as done.
@Suite(.timeLimit(.minutes(1))) struct CLILoginTests {
    let machine = FakeMachine()
    let terminal: FakeLoginTerminal

    init() {
        terminal = FakeLoginTerminal(clock: machine.clock)
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        machine.installCommand("codex", in: "/opt/homebrew/bin")
        machine.variables = [
            "PATH": "/usr/bin:/bin", "HOME": machine.home, "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CLAUDE_CONFIG_DIR": "/elsewhere", "CODEX_HOME": "/elsewhere-codex",
        ]
    }

    var login: CLILogin {
        var environment = machine.environment
        environment.terminals = terminal
        return CLILogin(environment: environment)
    }

    /// The CLI writing a Claude login into the folder it was given.
    func writesClaudeLogin() {
        let machine = machine
        terminal.login = { request in
            let home = request.environment["CLAUDE_CONFIG_DIR"] ?? machine.home + "/.claude"
            machine.makeClaudeHome(fileCredential: Claude.oauth(token: "new", refreshToken: "new-r", expiresAtMs: 4_000_000_000_000), at: home)
        }
    }

    func writesCodexLogin() {
        let machine = machine
        terminal.login = { request in
            let home = request.environment["CODEX_HOME"] ?? machine.home + "/.codex"
            try! FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
            machine.writeJSON(Codex.auth(token: "new", refreshToken: "new-r", accountID: "a"), to: home + "/auth.json")
        }
    }

    // MARK: what starts

    @Test func aClaudeAccountLogsInWithItsFolderAsTheConfigDirectory() async throws {
        writesClaudeLogin()
        let folder = machine.path(".claude-test")
        machine.makeFolder(".claude-test")

        let outcome = await login.run(.claude, home: folder)

        let request = try #require(terminal.requests.first)
        #expect(outcome == .loggedIn)
        #expect(request.executable == "/opt/homebrew/bin/claude")
        #expect(request.arguments == ["auth", "login"])
        #expect(request.environment["CLAUDE_CONFIG_DIR"] == folder)
        #expect(request.environment["CODEX_HOME"] == nil)
        #expect(request.environment["CLAUDECODE"] == nil)
        #expect(request.environment["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(request.environment["TERM"] == "xterm-256color")
        #expect(request.environment["HOME"] == machine.home)
        #expect(request.currentDirectory == machine.home)
    }

    @Test func aCodexAccountLogsInWithItsFolderAsCodexHome() async throws {
        writesCodexLogin()
        let folder = machine.path(".codex-work")
        machine.makeFolder(".codex-work")

        let outcome = await login.run(.codex, home: folder)

        let request = try #require(terminal.requests.first)
        #expect(outcome == .loggedIn)
        #expect(request.executable == "/opt/homebrew/bin/codex")
        #expect(request.arguments == ["login"])
        #expect(request.environment["CODEX_HOME"] == folder)
        #expect(request.environment["CLAUDE_CONFIG_DIR"] == nil)
    }

    @Test func aDefaultAccountLogsInWithoutAFolderVariable() async throws {
        writesClaudeLogin()
        _ = await login.run(.claude, home: machine.home + "/.claude")
        writesCodexLogin()
        _ = await login.run(.codex, home: machine.home + "/.codex")

        let requests = terminal.requests
        #expect(requests.count == 2)
        for request in requests {
            #expect(request.environment["CLAUDE_CONFIG_DIR"] == nil)
            #expect(request.environment["CODEX_HOME"] == nil)
        }
        #expect(requests.map(\.arguments) == [["auth", "login"], ["login"]])
    }

    @Test func theCommandsFolderLeadsThePathSoAScriptFindsItsInterpreter() async throws {
        machine.installCommand("codex", in: machine.home + "/.local/bin")
        writesCodexLogin()

        _ = await login.run(.codex, home: machine.home + "/.codex")

        let request = try #require(terminal.requests.first)
        #expect(request.executable == machine.home + "/.local/bin/codex")
        #expect(request.environment["PATH"] == machine.home + "/.local/bin:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin")
    }

    @Test func theCommandIsLookedForInLocalBinThenPathThenHomebrew() {
        #expect(login.findCommand(.codex) == "/opt/homebrew/bin/codex")
        machine.installCommand("codex", in: "/usr/bin")
        #expect(login.findCommand(.codex) == "/usr/bin/codex")
        machine.installCommand("codex", in: machine.home + "/.local/bin")
        #expect(login.findCommand(.codex) == machine.home + "/.local/bin/codex")
    }

    // MARK: what counts as done

    @Test func exitingZeroWithoutALoginIsAFailure() async {
        machine.makeFolder(".claude-test")

        let outcome = await login.run(.claude, home: machine.path(".claude-test"))

        #expect(outcome == .failed("로그인 정보가 저장되지 않았어요"))
    }

    @Test func aLoginWrittenByACLIThatExitedNonZeroIsAFailure() async {
        writesClaudeLogin()
        terminal.exitCode = 1
        machine.makeFolder(".claude-test")

        let outcome = await login.run(.claude, home: machine.path(".claude-test"))

        #expect(outcome == .failed("로그인하지 못했어요 (종료 코드 1)"))
    }

    @Test func aKeychainLoginCountsAsALogin() async {
        let folder = machine.path(".claude-kc")
        machine.makeFolder(".claude-kc")
        let machine = machine
        terminal.login = { _ in
            machine.keychainCredential(Claude.oauth(token: "kc", refreshToken: "kc-r", expiresAtMs: 4_000_000_000_000), service: ClaudeKeychainService.name(home: folder, homeDirectory: machine.home))
        }

        #expect(await login.run(.claude, home: folder) == .loggedIn)
    }

    @Test func withoutTheCommandNothingStarts() async throws {
        try FileManager.default.removeItem(atPath: machine.files.systemRoot + "/opt/homebrew/bin/claude")

        #expect(await login.run(.claude, home: machine.path(".claude-test")) == .commandMissing)
        #expect(terminal.requests.isEmpty)
    }

    @Test func aCLIThatCannotStartIsAFailure() async {
        terminal.cannotStart = true

        #expect(await login.run(.claude, home: machine.path(".claude-test")) == .failed("claude를 실행하지 못했어요"))
    }

    @Test func theSessionIsStoppedOnceTheCLIExits() async throws {
        writesClaudeLogin()
        _ = await login.run(.claude, home: machine.home + "/.claude")

        #expect(try #require(terminal.sessions.first).stops == 1)
    }

    // MARK: waiting

    @Test func cancellingStopsTheCLIAndLeavesTheFolder() async throws {
        terminal.hangs = true
        machine.makeFolder(".claude-test")
        let login = login
        let folder = machine.path(".claude-test")

        let task = Task { await login.run(.claude, home: folder) }
        while terminal.sessions.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        task.cancel()
        let outcome = await task.value

        #expect(outcome == .cancelled)
        #expect(try #require(terminal.sessions.first).stops == 1)
        #expect(FileManager.default.fileExists(atPath: folder))
    }

    @Test func aLoginNobodyFinishesIsStoppedAfterFifteenMinutes() async throws {
        terminal.hangs = true

        let outcome = await login.run(.claude, home: machine.path(".claude-test"))

        #expect(outcome == .failed("시간이 초과돼 로그인을 중단했어요"))
        #expect(try #require(terminal.sessions.first).stops == 1)
        #expect(machine.clock.now().timeIntervalSince(FakeMachine.sampleMoment) >= 15 * 60)
        #expect(machine.clock.now().timeIntervalSince(FakeMachine.sampleMoment) < 15 * 60 + 1)
    }
    @Test func aClockSetBackDuringALoginDoesNotStretchItsFifteenMinutes() async throws {
        terminal.hangs = true
        let login = login
        let clock = machine.clock
        let folder = machine.path(".claude-test")
        let begun = clock.uptime()

        let task = Task { await login.run(.claude, home: folder) }
        // The fake session moves the clock on each wait, so a moved clock means
        // the login has taken its start time and is waiting.
        while clock.uptime() == begun { try await Task.sleep(nanoseconds: 1_000_000) }
        clock.set(clock.now().addingTimeInterval(-24 * 60 * 60))
        // A limit stretched by the day the clock went back would run a day
        // more; stop at sixteen minutes so the test fails instead of waiting.
        let watchdog = Task {
            while !Task.isCancelled, clock.uptime() - begun < 16 * 60 { try? await Task.sleep(nanoseconds: 1_000_000) }
            task.cancel()
        }
        let outcome = await task.value
        watchdog.cancel()

        #expect(outcome == .failed("시간이 초과돼 로그인을 중단했어요"))
        #expect(clock.uptime() - begun >= 15 * 60)
        #expect(clock.uptime() - begun < 15 * 60 + 1)
    }
}

extension CLILoginTests {
    /// Codex can keep its login in the system keyring instead of auth.json;
    /// the app reads only auth.json, so the sheet says so.
    @Test func codexExitingZeroWithoutAuthJSONSaysTheKeyringMayHoldIt() async {
        machine.makeFolder(".codex-test")

        let outcome = await login.run(.codex, home: machine.path(".codex-test"))

        #expect(outcome == .failed("auth.json이 만들어지지 않았어요. Codex가 로그인 정보를 키체인에 두도록 설정돼 있으면 이 앱에서 인식할 수 없어요."))
    }

    @Test func claudeExitingZeroWithoutALoginSaysNoLoginWasMade() async {
        machine.makeFolder(".claude-test")

        let outcome = await login.run(.claude, home: machine.path(".claude-test"))

        #expect(outcome == .failed("로그인 정보가 저장되지 않았어요"))
    }
}

// MARK: - After the terminal closes

extension CLILoginTests {
    /// The CLI closed its terminal two seconds before the limit and is still
    /// running: its exit code is waited for only as long as the limit has left,
    /// and the limit is what the screen names then.
    @Test(arguments: [LoginMethod.browser, .deviceCode])
    func aCLIThatOutlivesItsTerminalNearTheLimitIsWaitedForOnlyUntilTheLimit(method: LoginMethod) async throws {
        terminal.closesTerminalAfter = 15 * 60 - 2
        let begun = machine.clock.uptime()

        let outcome = await login.run(.claude, home: machine.path(".claude-test"), method: method, conversation: LoginConversation())

        let session = try #require(terminal.sessions.first)
        #expect(outcome == .failed(CLILogin.timedOut))
        #expect(session.exitWaits.count == 1)
        #expect(try #require(session.exitWaits.first) <= 2)
        #expect(machine.clock.uptime() - begun <= 15 * 60)
        #expect(session.stops == 1)
    }

    /// A CLI that ends without an exit code well before the limit failed, not
    /// the limit.
    @Test func aCLIGoneWithoutAnExitCodeEarlyIsAFailure() async throws {
        terminal.closesTerminalAfter = 60

        let outcome = await login.run(.claude, home: machine.path(".claude-test"))

        #expect(outcome == .failed("로그인하지 못했어요"))
    }

    @Test func cancellingWhileTheCLIOutlivesItsTerminalStopsIt() async throws {
        terminal.closesTerminalAfter = 0
        terminal.outlivesItsTerminal = true
        let login = login
        let terminal = terminal
        let folder = machine.path(".claude-test")

        let task = Task { await login.run(.claude, home: folder) }
        while terminal.sessions.first?.exitWaits.isEmpty ?? true { try await Task.sleep(nanoseconds: 1_000_000) }
        task.cancel()
        let outcome = await task.value

        #expect(outcome == .cancelled)
        #expect(try #require(terminal.sessions.first).stops == 1)
    }

    /// The CLI wrote auth.json, but the folder can no longer be searched: the
    /// file is there, so the keyring is not the reason (spec 4.14).
    @Test func codexAuthJSONThatIsThereButCannotBeReadIsAPlainFailure() async throws {
        writesCodexLogin()
        machine.makeFolder(".codex-test")
        let folder = machine.path(".codex-test")
        let writes = terminal.login
        terminal.login = { request in
            writes(request)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        let outcome = await login.run(.codex, home: folder)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        #expect(FileManager.default.fileExists(atPath: folder + "/auth.json"))
        #expect(outcome == .failed(CLILogin.noClaudeLogin))
    }
}
