import Foundation
import Testing
@testable import UsageCore

/// Which folders under the home are Accounts (AC-1) and what they start out as
/// (AC-3, AC-4 defaults).
@Suite struct AccountDiscoveryTests {
    let machine = FakeMachine()

    func found() async -> [AccountSnapshot] { await machine.restore().accounts }

    /// The home this Mac has: four logins, another app's `.codexbar` with no
    /// `auth.json`, the `.claude.json` file and a `.claude2` link to `.claude-sub`.
    /// `.claude2` is already outside the name pattern, so `.claude-alias`, a link
    /// that fits it, is what has to be dropped as a duplicate.
    @Test func theMeasuredHomeHoldsFourAccountsAndTheLinkIsADuplicate() async {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeCodexAccount(".codex")
        machine.makeCodexAccount(".codex-work")
        machine.makeFolder(".codexbar")
        machine.writeJSON(["oauthAccount": ["emailAddress": "someone@example.com"]], to: machine.path(".claude.json"))
        machine.symlink(".claude2", to: machine.path(".claude-sub"))
        machine.symlink(".claude-alias", to: machine.path(".claude-sub"))

        let accounts = await found()

        #expect(accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
        #expect(accounts.map(\.home) == [".claude", ".claude-sub", ".codex", ".codex-work"].map(machine.path))
        #expect(accounts.map(\.provider) == [.claude, .claude, .codex, .codex])
    }

    @Test func aFolderWithNoLoginIsNotAnAccount() async {
        machine.makeFolder(".claude")                                   // no credential anywhere
        machine.makeFolder(".codex")                                    // no auth.json
        machine.makeFolder(".codex-work")
        machine.writeJSON(["auth_mode": "chatgpt", "OPENAI_API_KEY": NSNull()], to: machine.path(".codex-work/auth.json"))
        machine.makeFolder(".claude-sub")
        machine.writeJSON(["mcpOAuth": [:]], to: machine.path(".claude-sub/.credentials.json"))

        #expect(await found().isEmpty)
    }

    @Test func aKeychainLoginAloneMakesAClaudeAccount() async {
        machine.makeKeychainClaudeAccount(".claude-sub")

        #expect(await found().map(\.name) == ["claude-sub"])
    }

    @Test func aFileNamedLikeAnAccountIsNotOne() async {
        try! Data("{}".utf8).write(to: URL(fileURLWithPath: machine.path(".codex-file")))
        machine.makeCodexAccount(".codex")

        #expect(await found().map(\.name) == ["codex"])
    }

    @Test(arguments: [".claudex", ".claude_sub", ".claude-", ".claude-a.b", ".claude-한글", "claude-sub", ".codex.bak", ".codexbar"])
    func aFolderOutsideTheNamePatternIsNotAnAccount(folder: String) async {
        machine.makeClaudeAccount(folder)
        machine.makeCodexAccount(folder)

        #expect(await found().isEmpty)
    }

    @Test func letterDigitDashAndUnderscoreAreAllowedInTheName() async {
        machine.makeCodexAccount(".codex-Work_2-b")

        #expect(await found().map(\.name) == ["codex-Work_2-b"])
    }

    /// The real folder stays even when the link sorts first by name.
    @Test func ofTwoPathsToOneFolderTheOneThatIsNotALinkStays() async {
        machine.makeCodexAccount(".codex-z")
        machine.symlink(".codex-a", to: machine.path(".codex-z"))

        #expect(await found().map(\.home) == [machine.path(".codex-z")])
    }

    @Test func whenEveryPathIsALinkTheFirstByNameStays() async {
        let elsewhere = machine.root + "/elsewhere"
        try! FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        machine.writeJSON(Codex.auth(token: "t", refreshToken: "r", accountID: "a"), to: elsewhere + "/auth.json")
        machine.symlink(".codex-b", to: elsewhere)
        machine.symlink(".codex-a", to: elsewhere)

        #expect(await found().map(\.home) == [machine.path(".codex-a")])
    }

    @Test func theDefaultAccountsAreExactlyTheStandardHomes() async {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeCodexAccount(".codex")
        machine.makeCodexAccount(".codex-work")

        #expect(await found().map(\.isDefault) == [true, false, true, false])
    }
}

extension AccountDiscoveryTests {
    func linkedCodexElsewhere() -> String {
        let elsewhere = machine.root + "/elsewhere"
        try! FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        machine.writeJSON(Codex.auth(token: "t", refreshToken: "r", accountID: "a"), to: elsewhere + "/auth.json")
        return elsewhere
    }

    /// Found and added-by-hand paths are weighed by one rule: with every path a
    /// link, the first by name stays, whichever way it was found.
    @Test(arguments: [(".aaa", ".codex-z", ".aaa"), (".zzz", ".codex-a", ".codex-a")])
    func whenEveryPathIsALinkTheFirstByNameStaysAcrossBothWaysOfFinding(added: String, scanned: String, kept: String) async throws {
        let elsewhere = linkedCodexElsewhere()
        machine.symlink(added, to: elsewhere)
        machine.symlink(scanned, to: elsewhere)
        try SettingsStore(environment: machine.environment).update { $0.addFolder(machine.path(added)) }

        #expect(await found().map(\.home) == [machine.path(kept)])
    }
}
