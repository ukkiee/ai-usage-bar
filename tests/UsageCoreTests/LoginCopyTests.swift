import Foundation
import Testing
@testable import UsageCore

/// Two Accounts holding the same login are both copies (AC-2). Only the judgement
/// is here; what a copy may not do is in CodexTokenRefreshTests and DelegatedRefreshTests.
@Suite struct LoginCopyTests {
    let machine = FakeMachine()

    func copies() async -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: await machine.restore().accounts.map { ($0.name, $0.isCopy) })
    }

    @Test func twoCodexHomesWithTheSameRefreshTokenAreBothCopies() async {
        machine.makeCodexAccount(".codex", refreshToken: "shared")
        machine.makeCodexAccount(".codex-backup", refreshToken: "shared")
        machine.makeCodexAccount(".codex-work", refreshToken: "own")

        #expect(await copies() == ["codex": true, "codex-backup": true, "codex-work": false])
    }

    @Test func aClaudeKeychainLoginAndAClaudeFileLoginWithOneRefreshTokenAreCopies() async {
        machine.makeClaudeAccount(".claude", refreshToken: "shared")
        machine.makeKeychainClaudeAccount(".claude-old", refreshToken: "shared")
        machine.makeClaudeAccount(".claude-sub", refreshToken: "other")

        #expect(await copies() == ["claude": true, "claude-old": true, "claude-sub": false])
    }

    @Test func accountsWithDifferentRefreshTokensAreNotCopies() async {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeCodexAccount(".codex")
        machine.makeCodexAccount(".codex-work")

        #expect(await copies() == ["claude": false, "claude-sub": false, "codex": false, "codex-work": false])
    }

    /// Nothing to compare is not the same login.
    @Test func loginsWithNoRefreshTokenAreNotCopies() async {
        for folder in [".codex", ".codex-work"] {
            machine.makeFolder(folder)
            machine.writeJSON(["tokens": ["access_token": "a"]], to: machine.path(folder + "/auth.json"))
        }

        #expect(await copies() == ["codex": false, "codex-work": false])
    }

    @Test func theSameFolderUnderTwoNamesIsOneAccountNotTwoCopies() async {
        machine.makeCodexAccount(".codex-work")
        machine.symlink(".codex-2", to: machine.path(".codex-work"))

        #expect(await copies() == ["codex-work": false])
    }
}

/// Where a Claude Account's email comes from (4.3).
@Suite struct ClaudeEmailTests {
    let machine = FakeMachine()

    func emails() async -> [String?] { await machine.restore().accounts.map(\.email) }

    func writeEmail(_ email: String, to path: String) {
        machine.writeJSON(["numStartups": 3, "oauthAccount": ["emailAddress": email, "organizationName": "x"]], to: path)
    }

    @Test func theDefaultAccountsEmailIsInTheHomesClaudeJSONAndTheOthersInTheirOwnFolder() async {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        writeEmail("main@example.com", to: machine.path(".claude.json"))
        writeEmail("inside@example.com", to: machine.path(".claude/.claude.json"))
        writeEmail("sub@example.com", to: machine.path(".claude-sub/.claude.json"))

        #expect(await emails() == ["main@example.com", "sub@example.com"])
    }

    @Test func withNoClaudeJSONThereIsNoEmail() async {
        machine.makeClaudeAccount(".claude-sub")
        machine.writeJSON(["numStartups": 3], to: machine.path(".claude.json"))

        #expect(await emails() == [nil])
    }
}
