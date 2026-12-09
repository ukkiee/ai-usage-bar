import Foundation
import Testing
@testable import UsageCore

/// One round's limit requests and its token ledger use the same login: the one
/// the round renewed or read again (G2, AC-7, AC-22, spec 13.3, 4.14). And a
/// settings change asked for during the restore at launch is applied after it.
@Suite(.timeLimit(.minutes(1))) struct RoundLoginTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))
    var codex: String { machine.path(".codex") }
    var codexB: String { machine.path(".codex-b") }

    typealias Usage = LedgerLog.Usage

    func rollout(tokens: Int, creator: String) -> [String] {
        [
            LedgerLog.sessionMeta(creator: creator, at: "2026-11-30T00:00:00Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: tokens, total: tokens), last: Usage(input: tokens, total: tokens)),
        ]
    }

    func tokens(_ ledger: TokenLedger, _ account: String) -> Int {
        ledger.usage(account: account, period: .last7Days).tokenUsage
    }

    /// The Codex CLI logs `.codex` in as another ChatGPT account under
    /// `auth.lock` while the app's token request is out. The round's limit read
    /// goes out with the new account id, and the tokens that account made are
    /// the home's, in this round and the next.
    @Test func aLoginTheCLIWroteDuringTheTokenRequestIsTheOneTheLedgerUses() async throws {
        let machine = machine
        let lockPath = codex + "/auth.lock"
        machine.makeCodexAccount(".codex", token: Codex.jwt(exp: machine.clock.now().timeIntervalSince1970 + 60, tag: "old"), refreshToken: "old", accountID: "acct-old")
        machine.makeCodexAccount(".codex-b", accountID: "acct-b")
        FileManager.default.createFile(atPath: lockPath, contents: Data())
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": "new", "refresh_token": "new"]))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.onSend { request in
            guard request.url.absoluteString == Self.tokenURL else { return }
            let fd = open(lockPath, O_RDONLY)
            guard fd >= 0 else { return }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { return }
            machine.makeCodexAccount(".codex", token: "cli-access", refreshToken: "cli-refresh", accountID: "acct-new")
        }
        // Made by the account the CLI logged in, in the other home's log folder:
        // its owner is the home whose login names that account.
        machine.writeLog(rollout(tokens: 100, creator: "acct-new"), to: ".codex-b/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl")

        let engine = UsageEngine(environment: machine.environment)
        _ = await engine.refresh()
        let headers = machine.http.requests.filter { $0.url.absoluteString == Codex.usageURL }.map { $0.headers["ChatGPT-Account-Id"] }
        try #require(headers.contains("acct-new"), "the round's limit read used the CLI's login")
        let first = try #require(await engine.waitForTokenLedger().tokenLedger)
        #expect(tokens(first, codex) == 100)
        #expect(tokens(first, codexB) == 0)

        let next = try #require(await engine.refresh().tokenLedger)
        #expect(tokens(next, codex) == 100)
        #expect(tokens(next, codexB) == 0)
    }

    @Test(.holdsAThread) func aSettingsChangeDuringTheRestoreReturnsOnceTheRestoreHasEnded() async throws {
        machine.makeCodexAccount(".codex")
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let gate = Gate.onRead("/.codex/auth.json", on: machine)
        defer { gate.open() }
        let engine = UsageEngine(environment: machine.environment)
        let restoring = Task { await engine.restore() }
        try await machine.waitUntil("the restore reads the login") { gate.reached }

        try SettingsStore(environment: machine.environment).update { $0.setName("renamed", for: codex) }
        let answer = Box<Snapshot>()
        let changing = Task { answer.set(await engine.settingsChanged()) }
        for _ in 0..<200 where answer.value == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        #expect(answer.value == nil, "settingsChanged returned while the restore ran")

        gate.open()
        _ = await changing.value
        let restored = await restoring.value
        #expect(restored.accounts.map(\.name) == ["renamed"])
        #expect(answer.value?.accounts.map(\.name) == ["renamed"])
    }
}
