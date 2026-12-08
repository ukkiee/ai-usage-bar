import Foundation
import Testing
@testable import UsageCore

/// Token renewals while an Account is being removed (app-login spec 4.10,
/// AC-10): no Delegated Refresh or Codex token refresh starts for a home
/// being removed, a sign-out waits for one already running, and the home is
/// let go however the removal ends. Claude Code, the CLIs and the token
/// server are fakes; nothing touches a real login, Keychain or Trash.
@Suite(.timeLimit(.minutes(1))) struct RenewalDuringRemovalTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    let cli: FakeSignOutCLI
    var now: Double { machine.clock.now().timeIntervalSince1970 }

    init() {
        cli = FakeSignOutCLI(machine)
        cli.install()
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
    }

    func makeExpiredClaude(_ folder: String) {
        machine.makeClaudeAccount(folder, token: folder + "-old", expiresAtMs: (now - 60) * 1000)
    }

    /// A Codex login a minute from expiry, inside the refresh margin.
    func makeExpiringCodex(_ folder: String) {
        machine.makeCodexAccount(folder, token: Codex.jwt(exp: now + 60, tag: folder), refreshToken: folder + "-refresh", accountID: folder + "-id")
    }

    func refresh(_ environment: Environment? = nil) async -> Snapshot {
        await UsageEngine(environment: environment ?? machine.environment).refresh()
    }

    /// The homes Claude Code was started for, in order.
    var refreshedHomes: [String?] { machine.terminal.requests.map { $0.environment["CLAUDE_CONFIG_DIR"] } }

    /// The refresh tokens sent to the Codex token server.
    var sentRefreshTokens: [String] {
        machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.compactMap { request in
            String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&")
                .first { $0.hasPrefix("refresh_token=") }
                .map { String($0.dropFirst("refresh_token=".count)) }
        }
    }

    // MARK: no renewal starts for a home being removed

    @Test func noDelegatedRefreshStartsForAHomeBeingRemovedWhileOthersStillDo() async {
        makeExpiredClaude(".claude-a")
        makeExpiredClaude(".claude-b")
        let a = machine.path(".claude-a"), b = machine.path(".claude-b")

        RenewalGate.shared.close(a)
        _ = await refresh()
        RenewalGate.shared.open(a)

        #expect(refreshedHomes == [b])

        _ = await refresh()

        #expect(refreshedHomes == [b, a])
    }

    @Test func noCodexTokenRefreshStartsForAHomeBeingRemovedWhileOthersStillDo() async {
        makeExpiringCodex(".codex-a")
        makeExpiringCodex(".codex-b")
        let a = machine.path(".codex-a")

        RenewalGate.shared.close(a)
        _ = await refresh()
        RenewalGate.shared.open(a)

        #expect(sentRefreshTokens == [".codex-b-refresh"])

        _ = await refresh()

        #expect(sentRefreshTokens.filter { $0 == ".codex-a-refresh" }.count == 1)
    }
}
