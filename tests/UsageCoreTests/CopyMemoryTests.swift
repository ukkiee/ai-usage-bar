import Foundation
import Testing
@testable import UsageCore

/// A copy stays a copy after the real login rotates away from it (AC-2, spec
/// 4.2): the folder still holding the old login is never refreshed with it, the
/// rotated one goes on refreshing, and logging the old folder in again frees it.
/// Each step is a new engine, as after the app starts again.
@Suite(.timeLimit(.minutes(1))) struct CopyMemoryTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }

    init() {
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": "new-access", "refresh_token": "next-refresh"]))
    }

    func refresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    func copies(_ snapshot: Snapshot) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.name, $0.isCopy) })
    }

    func copyWarnings(_ snapshot: Snapshot) -> [String: String?] {
        let rows = SettingsModel(snapshot: snapshot, settings: AppSettings(), launchAtLogin: true, version: "0.1.0", homeDirectory: machine.home, now: .now).accounts
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0.copyWarning) })
    }

    var refreshTokensSent: [String?] {
        machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.map { request in
            String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&")
                .first { $0.hasPrefix("refresh_token=") }
                .map { String($0.dropFirst("refresh_token=".count)) }
        }
    }

    /// A Codex login five minutes from expiry, the moment the app refreshes it.
    func codexLogin(_ folder: String, refreshToken: String) {
        machine.makeCodexAccount(folder, token: Codex.jwt(exp: now + 300, tag: folder), refreshToken: refreshToken)
    }

    @Test func aCodexFolderStillHoldingTheOldLoginStaysACopyUntilItIsLoggedInAgain() async {
        codexLogin(".codex", refreshToken: "shared")
        codexLogin(".codex-backup", refreshToken: "shared")

        let both = await refresh()
        #expect(copies(both) == ["codex": true, "codex-backup": true])
        #expect(refreshTokensSent.isEmpty)

        codexLogin(".codex", refreshToken: "rotated")
        let rotated = await refresh()
        #expect(copies(rotated) == ["codex": false, "codex-backup": true])
        #expect(refreshTokensSent == ["rotated"])
        #expect(copyWarnings(rotated) == ["codex": nil, "codex-backup": SettingsAccountRow.copyWarningText])

        codexLogin(".codex-backup", refreshToken: "logged-in-again")
        let freed = await refresh()
        #expect(copies(freed) == ["codex": false, "codex-backup": false])
        #expect(refreshTokensSent == ["rotated", "logged-in-again"])
        #expect(copyWarnings(freed) == ["codex": nil, "codex-backup": nil])
    }

    @Test func aClaudeFolderStillHoldingTheOldLoginNeverStartsClaudeCodeUntilItIsLoggedInAgain() async {
        let expired = (now - 60) * 1000
        machine.makeClaudeAccount(".claude", refreshToken: "shared", expiresAtMs: expired)
        machine.makeClaudeAccount(".claude-backup", refreshToken: "shared", expiresAtMs: expired)
        machine.terminal.play.refresh = .never
        try! FileManager.default.createDirectory(atPath: machine.home + "/.local/bin", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: machine.home + "/.local/bin/claude", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

        let both = await refresh()
        #expect(copies(both) == ["claude": true, "claude-backup": true])
        #expect(machine.terminal.requests.isEmpty)

        machine.makeClaudeAccount(".claude", refreshToken: "rotated", expiresAtMs: expired)
        let rotated = await refresh()
        #expect(copies(rotated) == ["claude": false, "claude-backup": true])
        #expect(machine.terminal.requests.map { $0.environment["CLAUDE_CONFIG_DIR"] } == [nil])

        machine.makeClaudeAccount(".claude-backup", refreshToken: "logged-in-again", expiresAtMs: expired)
        let freed = await refresh()
        #expect(copies(freed) == ["claude": false, "claude-backup": false])
        #expect(machine.terminal.requests.map { $0.environment["CLAUDE_CONFIG_DIR"] } == [nil, machine.path(".claude-backup")])
    }

    /// A state folder refusing writes keeps no copy on disk and sends no refresh token.
    @Test func aCopyThatCannotBeRememberedOnDiskLeavesEveryRefreshTokenUnsent() async throws {
        codexLogin(".codex", refreshToken: "shared")
        codexLogin(".codex-backup", refreshToken: "shared")
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: machine.state)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: machine.state) }

        _ = await refresh()
        codexLogin(".codex", refreshToken: "rotated")
        let rotated = await refresh()

        #expect((try? FileManager.default.contentsOfDirectory(atPath: machine.state))?.isEmpty == true)
        #expect(machine.log.text.contains("could not remember the login copies") && copies(rotated)["codex"] == false)
        #expect(refreshTokensSent.isEmpty)
    }
}
