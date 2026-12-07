import Foundation
import Testing
@testable import UsageCore

/// The records that keep a refresh from repeating (AC-2, AC-6, AC-7, spec 4.14):
/// each is on disk before what it guards happens, so a record that cannot be
/// written holds the action back, and a restarted app (a new engine; nothing is
/// kept in the process) finds it. A broken line costs that line's entry only.
@Suite(.timeLimit(.minutes(1))) struct ProtectionRecordTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }

    init() {
        machine.variables = ["PATH": machine.root + "/path1", "HOME": machine.home]
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": "new-access", "refresh_token": "next-refresh"]))
        machine.terminal.play.refresh = .never
        try! FileManager.default.createDirectory(atPath: machine.home + "/.local/bin", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: machine.home + "/.local/bin/claude", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    }

    /// One refresh by a newly started app.
    @discardableResult
    func restartAndRefresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    var refreshTokensSent: [String?] {
        machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.map { request in
            String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&")
                .first { $0.hasPrefix("refresh_token=") }
                .map { String($0.dropFirst("refresh_token=".count)) }
        }
    }

    var claudeStarts: [String?] { machine.terminal.requests.map { $0.environment["CLAUDE_CONFIG_DIR"] } }

    func expiredClaude(_ folder: String, refreshToken: String? = nil) {
        machine.makeClaudeAccount(folder, token: folder + "-old", refreshToken: refreshToken, expiresAtMs: (now - 60) * 1000)
    }

    /// A Codex login five minutes from expiry, the moment the app refreshes it.
    func codexLogin(_ folder: String, refreshToken: String) {
        machine.makeCodexAccount(folder, token: Codex.jwt(exp: now + 300, tag: folder), refreshToken: refreshToken)
    }

    func setMode(_ mode: Int, _ path: String) {
        try! FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    /// The app state folder refusing writes, with the probe folder Claude Code
    /// starts in already there.
    func lockStateFolder() {
        try! FileManager.default.createDirectory(atPath: machine.state + "/claude-probe", withIntermediateDirectories: true)
        setMode(0o555, machine.state)
    }

    func writeState(_ name: String, lines: [String]) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(("{\n" + lines.joined(separator: ",\n") + "\n}\n").utf8).write(to: URL(fileURLWithPath: machine.state + "/" + name))
    }

    // MARK: Written first, or not done

    @Test func aRefreshAttemptThatCannotBeRecordedNeverStartsClaudeCodeAcrossRestarts() async {
        expiredClaude(".claude")
        lockStateFolder()
        defer { setMode(0o755, machine.state) }

        let first = await restartAndRefresh()
        #expect(claudeStarts.isEmpty)
        #expect(first.accounts.first?.problem == .loginExpired)
        machine.clock.advance(by: 300)
        await restartAndRefresh()
        #expect(claudeStarts.isEmpty)

        setMode(0o755, machine.state)
        await restartAndRefresh()
        #expect(claudeStarts.count == 1)
        machine.clock.advance(by: 300)
        await restartAndRefresh()
        #expect(claudeStarts.count == 1)
    }

    @Test func aTokenRequestThatCannotBeRecordedFirstIsNeverSentAcrossRestarts() async {
        codexLogin(".codex", refreshToken: "live")
        lockStateFolder()
        defer { setMode(0o755, machine.state) }

        let first = await restartAndRefresh()
        #expect(refreshTokensSent.isEmpty)
        #expect(first.accounts.first?.problem == nil)
        machine.clock.advance(by: 60)
        await restartAndRefresh()
        #expect(refreshTokensSent.isEmpty)

        setMode(0o755, machine.state)
        await restartAndRefresh()
        #expect(refreshTokensSent == ["live"])
    }

    /// The app ends right after sending, before the answer is saved: at the next
    /// start the token it sent counts as spent and is never sent again.
    @Test func aTokenSentWhoseAnswerWasNeverSavedCountsAsSpentAtTheNextStart() async throws {
        codexLogin(".codex", refreshToken: "live")
        let authPath = machine.path(".codex/auth.json")
        let lostPath = machine.state + "/rotation-lost.json"
        let loginBefore = try Data(contentsOf: URL(fileURLWithPath: authPath))
        let atSend = Box<Data>()
        machine.http.onSend { request in
            guard request.url.absoluteString == Self.tokenURL,
                  let record = FileManager.default.contents(atPath: lostPath) else { return }
            atSend.set(record)
        }

        await restartAndRefresh()
        let record = try #require(atSend.value)
        #expect(String(decoding: record, as: UTF8.self).contains(LoginCopies.fingerprint("live")))

        try record.write(to: URL(fileURLWithPath: lostPath))
        try loginBefore.write(to: URL(fileURLWithPath: authPath))
        let next = await restartAndRefresh()

        #expect(refreshTokensSent == ["live"])
        #expect(next.accounts.first?.problem == .loginExpired)
        #expect(machine.log.text.contains("codex login"))
    }

    // MARK: A broken line

    @Test(arguments: [true, false])
    func aBrokenLineInTheAttemptsCostsOnlyItsOwnHome(brokenFirst: Bool) async throws {
        expiredClaude(".claude-a")
        expiredClaude(".claude-b")
        let broken = "\"\(machine.path(".claude-a"))\" {\"at\":\(now - 60),\"outcome\":\"started\"}"
        let sound = "\"\(machine.path(".claude-b"))\":{\"at\":\(now - 60),\"uptime\":\(machine.clock.uptime() - 60),\"outcome\":\"started\"}"
        try writeState("delegated-refresh.json", lines: brokenFirst ? [broken, sound] : [sound, broken])

        await restartAndRefresh()

        #expect(claudeStarts == [machine.path(".claude-a")])
    }

    @Test(arguments: [true, false])
    func aBrokenLineInTheLostRotationsCostsOnlyItsOwnHome(brokenFirst: Bool) async throws {
        codexLogin(".codex-a", refreshToken: "a-live")
        codexLogin(".codex-b", refreshToken: "b-spent")
        let broken = "\"\(machine.path(".codex-a"))\" {\"at\":\"2026-12-01T09:00:00Z\",\"consumedRefreshSha256\":\"\(LoginCopies.fingerprint("a-live"))\"}"
        let sound = "\"\(machine.path(".codex-b"))\":{\"at\":\"2026-12-01T09:00:00Z\",\"consumedRefreshSha256\":\"\(LoginCopies.fingerprint("b-spent"))\"}"
        try writeState("rotation-lost.json", lines: brokenFirst ? [broken, sound] : [sound, broken])

        let snapshot = await restartAndRefresh()

        #expect(refreshTokensSent == ["a-live"])
        #expect(snapshot.accounts.first { $0.home == machine.path(".codex-b") }?.problem == .loginExpired)
    }

    // MARK: A login that could not be read

    @Test func aCodexBackupUnreadableForOneRoundIsStillACopyOnceItReadsAgain() async {
        codexLogin(".codex", refreshToken: "shared")
        codexLogin(".codex-backup", refreshToken: "shared")
        await restartAndRefresh()

        codexLogin(".codex", refreshToken: "rotated")
        let backup = machine.path(".codex-backup/auth.json")
        setMode(0o000, backup)
        await restartAndRefresh()
        setMode(0o600, backup)
        let after = await restartAndRefresh()

        #expect(!refreshTokensSent.contains("shared"))
        #expect(after.accounts.first { $0.home == machine.path(".codex-backup") }?.isCopy == true)
    }

    @Test func aClaudeBackupUnreadableForOneRoundIsStillACopyOnceItReadsAgain() async {
        expiredClaude(".claude", refreshToken: "shared")
        expiredClaude(".claude-backup", refreshToken: "shared")
        await restartAndRefresh()

        expiredClaude(".claude", refreshToken: "rotated")
        let backup = machine.path(".claude-backup/.credentials.json")
        setMode(0o000, backup)
        await restartAndRefresh()
        setMode(0o600, backup)
        let after = await restartAndRefresh()

        #expect(!claudeStarts.contains(machine.path(".claude-backup")))
        #expect(after.accounts.first { $0.home == machine.path(".claude-backup") }?.isCopy == true)
    }

    /// The copy record itself unreadable: no refresh token is sent while what it
    /// holds is unknown, and it is not written over.
    @Test func anUnreadableCopyRecordSendsNoTokenAndIsNotWrittenOver() async throws {
        codexLogin(".codex", refreshToken: "shared")
        codexLogin(".codex-backup", refreshToken: "shared")
        await restartAndRefresh()
        let record = machine.state + "/login-copies.json"
        setMode(0o000, record)
        defer { setMode(0o600, record) }

        codexLogin(".codex", refreshToken: "rotated")
        await restartAndRefresh()
        setMode(0o600, record)

        #expect(!refreshTokensSent.contains("shared"))
        let kept = String(decoding: try Data(contentsOf: URL(fileURLWithPath: record)), as: UTF8.self)
        #expect(kept.contains(LoginCopies.fingerprint("shared")))
    }
}

/// Stored Usage Readings (spec 4.14, ticket 01): one Account's broken entry,
/// down to a syntax error in a single value, costs that Account alone.
@Suite struct StoredReadingLineTests {
    let machine = FakeMachine()
    var claude: String { machine.path(".claude") }
    var codex: String { machine.path(".codex") }
    var path: String { machine.state + "/readings.json" }

    init() {
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex")
    }

    static func line(_ id: String, provider: String, used: String) -> String {
        "\"\(id)\":{\"capturedAt\":\(FakeMachine.sampleMoment.timeIntervalSince1970),\"plan\":\"Max 20x\",\"provider\":\"\(provider)\",\"windows\":[{\"id\":\"weekly\",\"label\":\"\",\"used\":\(used)}]}"
    }

    func write(_ text: String) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    @Test func aSyntaxErrorInOneStoredValueLosesOnlyThatAccount() async throws {
        let text = "{\"version\":1,\"accounts\":{\n" + Self.line(claude, provider: "claude", used: "77") + ",\n" + Self.line(codex, provider: "codex", used: "1 0") + "\n}}\n"
        try write(text)

        let restored = await machine.restore()

        #expect(restored.accounts.first { $0.id == claude }?.reading?.window("weekly")?.used == 77)
        #expect(restored.accounts.first { $0.id == codex }?.reading == nil)
    }

    /// The app never makes a Reading without a Window (an answer without one is
    /// unreadable), so a stored one was not written by it.
    @Test func aStoredReadingWithoutWindowsIsDropped() async throws {
        let empty = "\"\(codex)\":{\"capturedAt\":\(FakeMachine.sampleMoment.timeIntervalSince1970),\"plan\":\"Pro\",\"provider\":\"codex\",\"windows\":[]}"
        try write("{\"version\":1,\"accounts\":{\n" + Self.line(claude, provider: "claude", used: "77") + ",\n" + empty + "\n}}\n")

        let restored = await machine.restore()

        #expect(restored.accounts.first { $0.id == claude }?.reading?.window("weekly")?.used == 77)
        #expect(restored.accounts.first { $0.id == codex }?.reading == nil)
    }

    @Test func savedReadingsKeepAnAccountToALineSoABrokenLineCostsOnlyIt() async throws {
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let read = await UsageEngine(environment: machine.environment).refresh()
        let claudeUsed = try #require(read.accounts.first { $0.id == claude }?.reading?.windows.first?.used)

        var lines = try String(contentsOfFile: path, encoding: .utf8).components(separatedBy: "\n")
        let codexLine = try #require(lines.firstIndex { $0.contains("\"" + codex + "\"") })
        #expect(lines.filter { $0.contains("\"" + claude + "\"") }.count == 1)
        lines[codexLine] = String(lines[codexLine].dropLast(3))
        try write(lines.joined(separator: "\n"))

        let restored = await machine.restore()

        #expect(restored.accounts.first { $0.id == claude }?.reading?.windows.first?.used == claudeUsed)
        #expect(restored.accounts.first { $0.id == codex }?.reading == nil)
    }
}
