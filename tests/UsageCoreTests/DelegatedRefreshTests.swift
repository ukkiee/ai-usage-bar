import Foundation
import Testing
@testable import UsageCore

/// Delegated Refresh (AC-6, spec 4.3, ADR 0002): an expired Claude login is
/// refreshed by starting Claude Code on a pseudo-terminal, never by the app
/// writing a credential. Claude Code is played by FakeTerminal on the fake clock.
@Suite struct DelegatedRefreshTests {
    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }

    init() {
        machine.variables = [
            "PATH": machine.root + "/path1:" + machine.root + "/path2",
            "HOME": machine.home,
            "LANG": "ko_KR.UTF-8",
            "CLAUDECODE": "1",
            "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CLAUDE_CODE_SSE_PORT": "1234",
            "CLAUDE_CONFIG_DIR": "/elsewhere",
        ]
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
    }

    /// A Claude home whose login expired a minute ago; Claude Code's refresh
    /// writes a new one into its file store, the way it owns that store.
    func makeExpiredAccount(_ folder: String = ".claude", refreshToken: String? = nil, expiredFor: Double = 60) {
        machine.makeClaudeAccount(folder, token: folder + "-old", refreshToken: refreshToken, expiresAtMs: (now - expiredFor) * 1000)
        let machine = machine
        let renewed = Fixture.body(["claudeAiOauth": Claude.oauth(token: folder + "-new", refreshToken: folder + "-next", expiresAtMs: (now + 8 * 3600) * 1000)])
        let path = machine.path(folder) + "/.credentials.json"
        machine.terminal.renew = { try! renewed.write(to: URL(fileURLWithPath: path)) }
    }

    @discardableResult
    func installClaude(_ folder: String) -> String {
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let path = folder + "/claude"
        FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        return path
    }

    var localBin: String { machine.home + "/.local/bin" }

    func refresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    var bearers: [String?] { machine.http.requests.map { $0.headers["Authorization"] } }

    func attempt(_ folder: String) -> [String: Any]? {
        let path = machine.state + "/delegated-refresh.json"
        let blob = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))) as? [String: Any]
        return blob?[machine.path(folder)] as? [String: Any]
    }

    // MARK: When it runs

    @Test func anExpiredLoginIsRefreshedByClaudeCodeAndReadAgain() async throws {
        makeExpiredAccount()
        installClaude(localBin)

        let snapshot = await refresh()

        #expect(machine.terminal.requests.count == 1)
        #expect(bearers == ["Bearer .claude-new"])
        #expect(snapshot.accounts.first?.problem == nil)
        #expect(attempt(".claude")?["outcome"] as? String == "refreshed")
        #expect(attempt(".claude")?["at"] as? Double == now0)
        #expect(machine.writesUnderHome.isEmpty)
    }

    var now0: Double { FakeMachine.sampleMoment.timeIntervalSince1970 }

    @Test func aValidLoginNeverStartsClaudeCode() async {
        machine.makeClaudeAccount(".claude", token: "valid", expiresAtMs: (now + 60) * 1000)
        installClaude(localBin)

        _ = await refresh()

        #expect(machine.terminal.requests.isEmpty)
        #expect(bearers == ["Bearer valid"])
    }

    @Test func aRefusedLoginThatHadNotExpiredIsRefreshedAndReadAgain() async {
        machine.makeClaudeAccount(".claude", token: "revoked", expiresAtMs: (now + 3600) * 1000)
        let machine = machine
        let renewed = Fixture.body(["claudeAiOauth": Claude.oauth(token: "fresh", expiresAtMs: (now + 8 * 3600) * 1000)])
        let path = machine.claudeHome + "/.credentials.json"
        machine.terminal.renew = { try! renewed.write(to: URL(fileURLWithPath: path)) }
        machine.http.reply(to: Claude.usageURL, bearer: "revoked", status: 401, body: Data("{}".utf8))
        installClaude(localBin)

        let snapshot = await refresh()

        #expect(machine.terminal.requests.count == 1)
        #expect(bearers == ["Bearer revoked", "Bearer fresh"])
        #expect(snapshot.accounts.first?.problem == nil)
    }

    // MARK: How Claude Code is started

    @Test func claudeCodeRunsInSafeModeInTheEmptyProbeFolderWithTheCleanedEnvironment() async throws {
        makeExpiredAccount(".claude-sub")
        let binary = installClaude(localBin)

        _ = await refresh()

        let request = try #require(machine.terminal.requests.first)
        #expect(request.executable == binary)
        #expect(request.arguments == ["--safe-mode"])
        #expect(request.currentDirectory == machine.state + "/claude-probe")
        #expect(request.rows == 40 && request.columns == 120)
        #expect(request.environment == [
            "PATH": machine.root + "/path1:" + machine.root + "/path2",
            "HOME": machine.home,
            "LANG": "ko_KR.UTF-8",
            "CLAUDE_CONFIG_DIR": machine.path(".claude-sub"),
            "TERM": "xterm-256color",
            "DISABLE_AUTOUPDATER": "1",
            "ENABLE_CLAUDEAI_MCP_SERVERS": "false",
        ])
        #expect(try FileManager.default.contentsOfDirectory(atPath: machine.state + "/claude-probe").isEmpty)
    }

    /// ~/.claude is Claude Code's own default; naming it would hash to another
    /// Keychain item than the one it uses.
    @Test func theDefaultAccountRunsWithoutAConfigDirectory() async throws {
        makeExpiredAccount(".claude")
        installClaude(localBin)

        _ = await refresh()

        let request = try #require(machine.terminal.requests.first)
        #expect(request.environment["CLAUDE_CONFIG_DIR"] == nil)
        #expect(request.environment["CLAUDECODE"] == nil)
        #expect(request.environment["TERM"] == "xterm-256color")
    }

    @Test(arguments: [
        (["local", "path1", "path2", "homebrew", "usrlocal"], "local"),
        (["path2", "homebrew", "usrlocal"], "path2"),
        (["path1", "path2"], "path1"),
        (["homebrew", "usrlocal"], "homebrew"),
        (["usrlocal"], "usrlocal"),
    ])
    func claudeIsLookedForInLocalBinThenPathThenHomebrewThenUsrLocal(installed: [String], expected: String) async throws {
        let folders = [
            "local": localBin,
            "path1": machine.root + "/path1",
            "path2": machine.root + "/path2",
            "homebrew": machine.root + "/system/opt/homebrew/bin",
            "usrlocal": machine.root + "/system/usr/local/bin",
        ]
        let reported = [
            "local": localBin, "path1": machine.root + "/path1", "path2": machine.root + "/path2",
            "homebrew": "/opt/homebrew/bin", "usrlocal": "/usr/local/bin",
        ]
        for name in installed { installClaude(folders[name]!) }
        makeExpiredAccount()

        _ = await refresh()

        #expect(machine.terminal.requests.first?.executable == reported[expected]! + "/claude")
    }

    @Test func aFileNamedClaudeThatCannotRunIsPassedOver() async throws {
        try FileManager.default.createDirectory(atPath: localBin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: localBin + "/claude", contents: Data(), attributes: [.posixPermissions: 0o644])
        installClaude(machine.root + "/path1")
        makeExpiredAccount()

        _ = await refresh()

        #expect(machine.terminal.requests.first?.executable == machine.root + "/path1/claude")
    }

    // MARK: How often

    /// Lets time pass until `seconds` after `start` on the clock that only moves forward.
    func moveOn(to seconds: Double, after start: Double) {
        machine.clock.advance(by: start + seconds - machine.clock.uptime())
    }

    @Test func claudeCodeStartsAtMostOncePerThirtyMinutesPerHome() async {
        makeExpiredAccount()
        machine.terminal.play.refresh = .never
        installClaude(localBin)
        let engine = UsageEngine(environment: machine.environment)
        let start = machine.clock.uptime()

        _ = await engine.refresh()
        moveOn(to: 30 * 60 - 1, after: start)
        _ = await engine.refresh()
        #expect(machine.terminal.requests.count == 1)

        moveOn(to: 30 * 60, after: start)
        _ = await engine.refresh()
        #expect(machine.terminal.requests.count == 2)
    }

    /// The wall clock set back, to just before the attempt or a day before it,
    /// neither starts Claude Code again within the thirty minutes nor holds it
    /// off past them. A new engine (the app started again) counts the same.
    @Test(.timeLimit(.minutes(1)), arguments: [1.0, 86_400.0])
    func aClockSetBackKeepsTheThirtyMinutes(secondsBeforeTheFirstStart: Double) async {
        makeExpiredAccount(expiredFor: 2 * 86_400)
        machine.terminal.play.refresh = .never
        installClaude(localBin)
        let engine = UsageEngine(environment: machine.environment)
        let start = machine.clock.uptime()

        _ = await engine.refresh()
        #expect(machine.terminal.requests.count == 1)
        machine.clock.set(FakeMachine.sampleMoment.addingTimeInterval(-secondsBeforeTheFirstStart))
        _ = await engine.refresh()
        #expect(machine.terminal.requests.count == 1)
        _ = await UsageEngine(environment: machine.environment).refresh()
        #expect(machine.terminal.requests.count == 1)

        moveOn(to: 30 * 60 - 1, after: start)
        _ = await engine.refresh()
        #expect(machine.terminal.requests.count == 1)
        moveOn(to: 30 * 60, after: start)
        _ = await engine.refresh()
        #expect(machine.terminal.requests.count == 2)
    }

    /// An app state folder that refuses writes holds Claude Code back: an attempt
    /// it could not record would not count once the app starts again.
    @Test(.timeLimit(.minutes(1))) func anAttemptThatCannotBeRecordedNeverStartsClaudeCode() async throws {
        makeExpiredAccount()
        machine.terminal.play.refresh = .never
        installClaude(localBin)
        try FileManager.default.createDirectory(atPath: machine.state + "/claude-probe", withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: machine.state)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: machine.state) }
        let start = machine.clock.uptime()

        _ = await refresh()
        moveOn(to: 5 * 60, after: start)
        _ = await refresh()

        #expect(!FileManager.default.fileExists(atPath: machine.state + "/delegated-refresh.json"))
        #expect(machine.log.text.contains("could not record the refresh attempt"))
        #expect(machine.terminal.requests.isEmpty)
    }

    /// One home's entry the app cannot read costs that home its record, and the
    /// others keep theirs, on disk too.
    @Test(.timeLimit(.minutes(1))) func aBrokenEntryInTheRecordLosesOnlyThatHomesAttempt() async throws {
        makeExpiredAccount(".claude-a")
        makeExpiredAccount(".claude-b")
        machine.terminal.play.refresh = .never
        installClaude(localBin)
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        let record = """
        {
          "\(machine.path(".claude-a"))" : { "at" : \(now - 60), "outcome" : "started" },
          "\(machine.path(".claude-b"))" : { "at" : 17961, "outcome" : started }
        }
        """
        try Data(record.utf8).write(to: URL(fileURLWithPath: machine.state + "/delegated-refresh.json"))

        _ = await refresh()
        #expect(machine.terminal.requests.map { $0.environment["CLAUDE_CONFIG_DIR"] } == [machine.path(".claude-b")])
        #expect(attempt(".claude-a")?["outcome"] as? String == "started")
        #expect(attempt(".claude-b")?["outcome"] as? String == "asked")

        machine.clock.advance(by: 5 * 60)
        _ = await refresh()
        #expect(machine.terminal.requests.count == 1)
    }

    /// How long Claude Code runs is measured on the clock that only moves
    /// forward: the wall clock set back meanwhile does not keep it running.
    @Test(.timeLimit(.minutes(1))) func aClockSetBackWhileClaudeCodeRunsDoesNotKeepItRunning() async {
        makeExpiredAccount()
        let clock = machine.clock
        machine.terminal.play.refresh = .afterSeconds(5)
        machine.terminal.renew = { clock.set(clock.now().addingTimeInterval(-10 * 60)) }
        installClaude(localBin)
        let start = machine.clock.uptime()

        _ = await refresh()

        #expect(machine.terminal.requests.count == 1)
        #expect(machine.clock.uptime() - start < DelegatedRefreshTiming().deadline + 1)
    }

    @Test func theAttemptIsRecordedBeforeClaudeCodeStarts() async {
        makeExpiredAccount()
        installClaude(localBin)
        let machine = machine
        let seen = Recorder<String?>()
        machine.terminal.onStart = { _ in
            let blob = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: machine.state + "/delegated-refresh.json")))) as? [String: Any]
            seen.add((blob?[machine.claudeHome] as? [String: Any])?["outcome"] as? String)
        }

        _ = await refresh()

        #expect(seen.values == ["started"])
    }

    @Test func anAttemptThatNeverFinishedStillCountsTowardTheThirtyMinutes() async throws {
        makeExpiredAccount()
        installClaude(localBin)
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        machine.writeJSON([machine.claudeHome: ["at": now - 60, "outcome": "started"]], to: machine.state + "/delegated-refresh.json")

        let snapshot = await refresh()

        #expect(machine.terminal.requests.isEmpty)
        #expect(snapshot.accounts.first?.problem == .loginExpired)
    }

    @Test func eachHomeHasItsOwnThirtyMinutes() async {
        makeExpiredAccount(".claude-a")
        makeExpiredAccount(".claude-b")
        machine.terminal.play.refresh = .never
        installClaude(localBin)

        _ = await refresh()

        #expect(Set(machine.terminal.requests.map { $0.environment["CLAUDE_CONFIG_DIR"] }) == [machine.path(".claude-a"), machine.path(".claude-b")])
    }

    // MARK: When it does not help

    @Test func withoutAClaudeCommandTheLoginReadsExpiredAndTheAttemptIsRecorded() async {
        makeExpiredAccount()

        let snapshot = await refresh()

        #expect(machine.terminal.requests.isEmpty)
        #expect(bearers.isEmpty)
        #expect(snapshot.accounts.first?.health(at: machine.clock.now()) == .loginExpired)
        #expect(attempt(".claude")?["outcome"] as? String == "no claude command")
        #expect(machine.log.text.contains("no claude command"))
    }

    @Test func aRefreshThatDoesNotComeReadsExpired() async {
        makeExpiredAccount()
        machine.terminal.play.refresh = .never
        installClaude(localBin)

        let snapshot = await refresh()

        #expect(machine.terminal.requests.count == 1)
        #expect(bearers.isEmpty)
        #expect(snapshot.accounts.first?.health(at: machine.clock.now()) == .loginExpired)
        #expect(attempt(".claude")?["outcome"] as? String == "asked")
        #expect(machine.log.text.contains("did not refresh"))
    }

    @Test func aClaudeThatCannotStartReadsExpired() async {
        makeExpiredAccount()
        machine.terminal.play.cannotStart = true
        installClaude(localBin)

        let snapshot = await refresh()

        #expect(snapshot.accounts.first?.problem == .loginExpired)
        #expect((attempt(".claude")?["outcome"] as? String)?.hasPrefix("could not start") == true)
    }

    @Test func twoCopiesOfOneLoginNeverStartClaudeCode() async {
        makeExpiredAccount(".claude", refreshToken: "shared")
        makeExpiredAccount(".claude-backup", refreshToken: "shared")
        installClaude(localBin)

        let snapshot = await refresh()

        #expect(snapshot.accounts.map(\.isCopy) == [true, true])
        #expect(machine.terminal.requests.isEmpty)
        #expect(snapshot.accounts.map { $0.health(at: machine.clock.now()) } == [.loginExpired, .loginExpired])
    }

    // MARK: Timing and stopping (claude_refresh.py)

    var session: FakeTerminalSession? { machine.terminal.sessions.first }

    @Test func theTrustQuestionIsAnsweredYesThenStatusIsTyped() async throws {
        makeExpiredAccount()
        installClaude(localBin)

        _ = await refresh()

        #expect(session?.typed == ["\u{1b}[B", "\r", "/status", "\r"])
    }

    /// Stopping between Claude Code receiving a new refresh token and storing it
    /// would throw the only valid copy away, so it runs on two seconds past the read-back.
    @Test func claudeCodeIsStoppedTwoSecondsAfterTheRefreshReadsBack() async throws {
        makeExpiredAccount()
        machine.terminal.play = .init(asksTrust: false, refresh: .afterSeconds(5))
        installClaude(localBin)

        let snapshot = await refresh()

        let stop = try #require(session?.stops.first)
        #expect(stop.elapsed >= 7 && stop.elapsed < 8)
        #expect(stop.grace == 3)
        #expect(session?.typed == [])
        #expect(snapshot.accounts.first?.problem == nil)
    }

    @Test func withoutARefreshClaudeCodeIsStoppedAtFortySeconds() async throws {
        makeExpiredAccount()
        machine.terminal.play.refresh = .never
        installClaude(localBin)

        _ = await refresh()

        let stops = try #require(session?.stops)
        #expect(stops.count == 1)
        #expect(stops[0].elapsed >= 40 && stops[0].elapsed < 40.5)
        #expect(stops[0].grace == 3)
    }

    @Test func nothingIsTypedAtABlankScreenHoweverLongItWaits() async {
        makeExpiredAccount()
        machine.terminal.play = .init(refresh: .never, blank: true)
        installClaude(localBin)

        _ = await refresh()

        #expect(session?.typed == [])
    }

    @Test func thePointerStopsMovingAfterThreeTriesWhenYesNeverComes() async {
        makeExpiredAccount()
        machine.terminal.play = .init(pointerMoves: false, refresh: .never)
        installClaude(localBin)

        _ = await refresh()

        #expect(session?.typed == ["\u{1b}[B", "\u{1b}[B", "\u{1b}[B"])
    }

    @Test func withoutATrustQuestionStatusIsTypedOnceSixSecondsHavePassed() async {
        makeExpiredAccount()
        machine.terminal.play = .init(asksTrust: false)
        installClaude(localBin)

        _ = await refresh()

        #expect(session?.typed == ["/status", "\r"])
        #expect(bearers == ["Bearer .claude-new"])
    }

    @Test func aClaudeCodeThatExitsByItselfIsReportedAsSuch() async {
        makeExpiredAccount()
        machine.terminal.play = .init(quits: true)
        installClaude(localBin)

        let snapshot = await refresh()

        #expect(snapshot.accounts.first?.problem == .loginExpired)
        #expect((attempt(".claude")?["outcome"] as? String)?.hasPrefix("exited by itself") == true)
        #expect(session?.stops.count == 1)
    }
}

final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Value] = []
    var values: [Value] { lock.withLock { recorded } }
    func add(_ value: Value) { lock.withLock { recorded.append(value) } }
}
