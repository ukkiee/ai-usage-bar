import Foundation
import Testing
@testable import UsageCore

/// A run that cannot make or open `instance.lock` (not one that finds it held
/// by another run) still makes its Menu-Bar Item and reads, but for that whole
/// run neither starts Claude Code nor asks for a Codex token: each Account is
/// read on the token it has, an expired one showing as an expired login
/// (G12, G1, AC-36, spec 4.14).
@Suite(.timeLimit(.minutes(1))) struct UnlockableStateFolderTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }

    /// One expired Claude login, one the usage endpoint refuses (401) before
    /// its expiry, and a Codex login five minutes from expiry: every way a
    /// round renews a login.
    init() {
        machine.makeClaudeAccount(".claude", token: "expired", expiresAtMs: (now - 60) * 1000)
        machine.makeClaudeAccount(".claude-work", token: "revoked", expiresAtMs: (now + 3600) * 1000)
        machine.http.reply(to: Claude.usageURL, bearer: "revoked", status: 401, body: Data("{}".utf8))
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        let codex = machine.path(".codex")
        try! FileManager.default.createDirectory(atPath: codex, withIntermediateDirectories: true)
        machine.writeJSON(Codex.auth(token: Codex.jwt(exp: now + 300, tag: "codex"), refreshToken: "codex-refresh", accountID: nil), to: codex + "/auth.json")
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": "new-access", "refresh_token": "next-refresh"]))
        let bin = machine.home + "/.local/bin"
        try! FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin + "/claude", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        machine.variables["PATH"] = bin
        machine.terminal.play.refresh = .never
    }

    /// The state folder is writable, so every protection record can be
    /// written; only the lock file cannot be opened (mode 000).
    func makeLockUnopenable() throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try #require(FileManager.default.createFile(atPath: machine.state + "/instance.lock", contents: Data(), attributes: [.posixPermissions: 0]))
    }

    var claudeCodeStarts: Int { machine.terminal.requests.count }
    var tokenRequests: Int { machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.count }

    @Test(arguments: [true, false])
    func aRunThatCannotOpenTheLockReadsButNeverRenewsALogin(lockOpens: Bool) async throws {
        if !lockOpens { try makeLockUnopenable() }

        let hold = SecondLaunch.holdStateFolder(machine.environment)
        #expect(!hold.endsThisCopy)
        #expect(hold.renewsLogins == lockOpens)
        let snapshot = await UsageEngine(environment: machine.environment, renewsLogins: hold.renewsLogins).refresh()

        let codex = try #require(snapshot.accounts.first { $0.provider == .codex })
        #expect(codex.reading != nil)
        #expect(snapshot.accounts.count == 3)
        if lockOpens {
            // The round itself reaches every renewal when it may.
            #expect(claudeCodeStarts == 2)
            #expect(tokenRequests == 1)
        } else {
            #expect(claudeCodeStarts == 0)
            #expect(tokenRequests == 0)
            let claude = snapshot.accounts.filter { $0.provider == .claude }
            #expect(claude.map(\.problem) == [.loginExpired, .loginExpired])
        }
    }

    /// A state folder that cannot be made (a file in its place) cannot hold a
    /// lock either; the run still starts.
    @Test func aStateFolderThatCannotBeMadeRunsWithoutRenewing() throws {
        try FileManager.default.createDirectory(atPath: (machine.state as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: machine.state) { try FileManager.default.removeItem(atPath: machine.state) }
        try #require(FileManager.default.createFile(atPath: machine.state, contents: Data()))

        let hold = SecondLaunch.holdStateFolder(machine.environment)
        #expect(!hold.endsThisCopy)
        #expect(!hold.renewsLogins)
    }
}
