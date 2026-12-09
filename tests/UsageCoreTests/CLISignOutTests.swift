import Foundation
import Testing
@testable import UsageCore

/// Signing a folder out through its Provider CLI and reading it back (spec 4.3,
/// 4.4, AC-2, AC-3): the command run, and a sign-out counted only when the
/// CLI exited 0 and the usual read finds no login left. Every CLI here is
/// `FakeSignOutCLI` on the fake machine; nothing touches a real CLI,
/// Keychain or home.
@Suite(.timeLimit(.minutes(1))) struct CLISignOutTests {
    let m = FakeMachine()
    var signOut: CLISignOut { CLISignOut(environment: m.environment) }

    func keychainItem(_ home: String) -> String { ClaudeKeychainService.name(home: home, homeDirectory: m.home) }

    // MARK: the command

    @Test func claudeRunsAuthLogoutOnceWithTheHomeAsWritten() async throws {
        let cli = FakeSignOutCLI(m)
        cli.install([.claude], in: m.home + "/.local/bin")
        m.makeKeychainClaudeAccount("Accounts/real")
        // A spelling through a link: the Keychain item is named after it, so it
        // must reach the CLI unresolved.
        m.symlink(".claude-alias", to: m.path("Accounts/real"))
        let alias = m.path(".claude-alias")
        m.keychainCredential(Claude.oauth(token: "a", refreshToken: "a-r", expiresAtMs: 4_000_000_000_000), service: keychainItem(alias))
        m.variables = ["PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": m.path("elsewhere"), "CLAUDECODE": "1", "CODEX_HOME": m.path("x")]

        let result = await signOut.run(.claude, home: alias)

        #expect(result == .signedOut)
        let request = try #require(m.processes.runs.only)
        #expect(request.executable == m.home + "/.local/bin/claude")
        #expect(request.arguments == ["auth", "logout"])
        #expect(request.environment?["CLAUDE_CONFIG_DIR"] == alias)
        #expect(request.environment?["CLAUDECODE"] == nil)
        #expect(request.environment?["CODEX_HOME"] == nil)
        #expect(request.environment?["PATH"]?.hasPrefix(m.home + "/.local/bin:") == true)
        #expect(request.timeout == 30)
        #expect(m.keychain.items[keychainItem(alias)] == nil)
    }

    @Test func codexRunsLogoutOnceWithItsHome() async throws {
        let cli = FakeSignOutCLI(m)
        cli.install([.codex])
        m.makeCodexAccount(".codex-work")
        let home = m.path(".codex-work")

        let result = await signOut.run(.codex, home: home)

        #expect(result == .signedOut)
        let request = try #require(m.processes.runs.only)
        #expect(request.executable == "/opt/homebrew/bin/codex")
        #expect(request.arguments == ["logout"])
        #expect(request.environment?["CODEX_HOME"] == home)
        #expect(request.environment?["CLAUDE_CONFIG_DIR"] == nil)
        #expect(request.timeout == 30)
        #expect(!FileManager.default.fileExists(atPath: home + "/auth.json"))
    }

    @Test func noCommandRunsNothingAndFails() async {
        _ = FakeSignOutCLI(m)
        m.makeCodexAccount(".codex-work")

        #expect(await signOut.run(.codex, home: m.path(".codex-work")) == .failed(.noCommand))
        #expect(m.processes.runs.isEmpty)
        #expect(m.log.text.contains("sign-out"))
    }

    // MARK: what counts as signed out

    @Test func anExitOtherThanZeroIsAFailureWhateverIsLeft() async {
        let cli = FakeSignOutCLI(m, behavior: .exits(1))
        cli.install()
        m.makeCodexAccount(".codex-work")

        #expect(await signOut.run(.codex, home: m.path(".codex-work")) == .failed(.exitCode(1)))
        #expect(m.processes.runs.count == 1)
    }

    @Test func aCLIPastItsLimitIsAFailure() async {
        let cli = FakeSignOutCLI(m, behavior: .timesOut)
        cli.install()
        m.makeKeychainClaudeAccount(".claude-sub")

        #expect(await signOut.run(.claude, home: m.path(".claude-sub")) == .failed(.timedOut))
        #expect(m.processes.runs.count == 1)
    }

    @Test func aCLIThatCannotStartIsAFailure() async {
        let cli = FakeSignOutCLI(m, behavior: .cannotStart)
        cli.install()
        m.makeKeychainClaudeAccount(".claude-sub")

        guard case .failed(.couldNotStart) = await signOut.run(.claude, home: m.path(".claude-sub")) else {
            Issue.record("a CLI that could not start counted otherwise")
            return
        }
    }

    @Test func exitZeroWithTheLoginStillThereIsAFailure() async {
        let cli = FakeSignOutCLI(m, behavior: .leavesLogin)
        cli.install()
        m.makeKeychainClaudeAccount(".claude-sub")
        m.makeCodexAccount(".codex-work")

        #expect(await signOut.run(.claude, home: m.path(".claude-sub")) == .failed(.loginRemains))
        #expect(await signOut.run(.codex, home: m.path(".codex-work")) == .failed(.loginRemains))
    }

    @Test func aClaudeTokenLeftInTheFileStoreIsAFailure() async {
        FakeSignOutCLI(m).install()
        let home = m.path(".claude-sub")
        m.makeKeychainClaudeAccount(".claude-sub")
        m.writeJSON(["claudeAiOauth": Claude.oauth(token: "file", refreshToken: "file-r", expiresAtMs: 4_000_000_000_000)], to: home + "/.credentials.json")
        // This CLI drops only the Keychain item.
        let keychain = m.keychain, item = keychainItem(home)
        m.processes.handler = { _ in
            keychain.items[item] = nil
            return ProcessResult(exitCode: 0, stdout: Data())
        }

        #expect(await signOut.run(.claude, home: home) == .failed(.loginRemains))
    }

    @Test func aKeychainThatCannotBeReadAfterwardsIsAFailure() async {
        FakeSignOutCLI(m).install()
        let home = m.path(".claude-sub")
        m.makeKeychainClaudeAccount(".claude-sub")
        let keychain = m.keychain, item = keychainItem(home)
        for answer in [KeychainRead.blocked, .failed("security exited 51")] {
            m.processes.handler = { _ in
                keychain.items[item] = answer
                return ProcessResult(exitCode: 0, stdout: Data())
            }

            guard case .failed(.unconfirmed) = await signOut.run(.claude, home: home) else {
                Issue.record("a Keychain read \(answer) after the sign-out counted otherwise")
                continue
            }
        }
    }

    @Test func aLoginFileThatCannotBeReadAfterwardsIsAFailure() async throws {
        FakeSignOutCLI(m).install()
        m.makeFolder(".claude-sub")
        m.makeFolder(".codex-work")
        let claudeFile = m.path(".claude-sub/.credentials.json"), codexFile = m.path(".codex-work/auth.json")
        let fm = FileManager.default
        m.processes.handler = { _ in
            for file in [claudeFile, codexFile] {
                FileManager.default.createFile(atPath: file, contents: Data("{}".utf8))
                try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file)
            }
            return ProcessResult(exitCode: 0, stdout: Data())
        }
        defer { for file in [claudeFile, codexFile] { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file) } }

        guard case .failed(.unconfirmed) = await signOut.run(.claude, home: m.path(".claude-sub")) else {
            Issue.record("an unreadable .credentials.json counted otherwise")
            return
        }
        guard case .failed(.unconfirmed) = await signOut.run(.codex, home: m.path(".codex-work")) else {
            Issue.record("an unreadable auth.json counted otherwise")
            return
        }
    }

    @Test func anAuthFileWithoutTokensCountsAsSignedOut() async {
        FakeSignOutCLI(m).install()
        m.makeCodexAccount(".codex-work")
        let file = m.path(".codex-work/auth.json")
        let machine = m
        m.processes.handler = { _ in
            machine.writeJSON(["OPENAI_API_KEY": NSNull()], to: file)
            return ProcessResult(exitCode: 0, stdout: Data())
        }

        #expect(await signOut.run(.codex, home: m.path(".codex-work")) == .signedOut)
    }

    @Test func aClaudeFileWithoutATokenCountsAsSignedOut() async {
        FakeSignOutCLI(m).install()
        m.makeKeychainClaudeAccount(".claude-sub")
        let home = m.path(".claude-sub")
        let keychain = m.keychain, item = keychainItem(home), machine = m
        m.processes.handler = { _ in
            keychain.items[item] = nil
            machine.writeJSON(["mcpOAuth": [:]], to: home + "/.credentials.json")
            return ProcessResult(exitCode: 0, stdout: Data())
        }

        #expect(await signOut.run(.claude, home: home) == .signedOut)
    }
}

extension Array {
    /// The one element, or nil when there are none or several.
    var only: Element? { count == 1 ? first : nil }
}
