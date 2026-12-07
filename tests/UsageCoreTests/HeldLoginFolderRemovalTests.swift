import Foundation
import Testing
@testable import UsageCore

/// A folder a CLI login holds, from its start until its group has ended after
/// the X, is neither moved nor forgotten under another name, nor with a folder
/// that holds it (spec 4.15 removal line, AC-42). The screen has let the login
/// go then, so no login folder is passed: only what the CLI login holds counts.
@Suite(.serialized, .timeLimit(.minutes(1))) struct HeldLoginFolderRemovalTests {
    let m = FakeMachine()

    /// A login whose CLI runs on in `home` until cancelled.
    func holdLogin(in home: String) async throws -> (Task<CLILoginOutcome, Never>, Environment) {
        m.installCommand("codex", in: "/opt/homebrew/bin")
        let terminals = FakeLoginTerminal(clock: m.clock)
        terminals.hangs = true
        var env = m.environment
        env.terminals = terminals
        let cli = CLILogin(environment: env)
        let login = Task { await cli.run(.codex, home: home) }
        try await m.waitUntil("the login's CLI started") { terminals.requests.count == 1 }
        return (login, env)
    }

    @Test func theRealFolderOfALoginStartedUnderAnAliasIsNotMoved() async throws {
        m.makeCodexAccount(".codex-real")
        m.makeCodexAccount(".codex-work")
        let accounts = await m.restore().accounts
        let real = try #require(accounts.first { $0.name == "codex-real" })
        let work = try #require(accounts.first { $0.name == "codex-work" })
        m.symlink(".codex-alias", to: m.path(".codex-real"))
        let (login, env) = try await holdLogin(in: m.path(".codex-alias"))
        defer { login.cancel() }
        let removal = AccountRemoval(environment: env)
        let before = SettingsStore(environment: env).load()
        let trash = FakeTrash()

        #expect(!removal.mayRemove(real, loginFolder: nil))
        #expect(removal.remove(real, trash: true, trasher: trash) == .failed(RemovalConfirmation.loggingIn))
        #expect(removal.remove(real, trash: false, trasher: trash) == .failed(RemovalConfirmation.loggingIn))
        #expect(trash.trashed.isEmpty)
        #expect(SettingsStore(environment: env).load() == before)
        #expect(removal.mayRemove(work, loginFolder: nil))
        #expect(removal.remove(work, trash: true, trasher: trash) == .removed)
        #expect(trash.trashed == [work.home])
        login.cancel()
        _ = await login.value
    }

    @Test func aFolderHoldingTheFolderOfALoginIsNotMoved() async throws {
        m.makeCodexAccount(".codex-outer")
        m.makeCodexAccount(".codex-work")
        let accounts = await m.restore().accounts
        let outer = try #require(accounts.first { $0.name == "codex-outer" })
        let work = try #require(accounts.first { $0.name == "codex-work" })
        m.makeFolder(".codex-outer/inner")
        let (login, env) = try await holdLogin(in: m.path(".codex-outer/inner"))
        defer { login.cancel() }
        let removal = AccountRemoval(environment: env)
        let trash = FakeTrash()

        #expect(!removal.mayRemove(outer, loginFolder: nil))
        #expect(removal.remove(outer, trash: true, trasher: trash) == .failed(RemovalConfirmation.loggingIn))
        #expect(trash.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: m.path(".codex-outer/inner")))
        #expect(removal.remove(work, trash: true, trasher: trash) == .removed)
        #expect(trash.trashed == [work.home])
        login.cancel()
        _ = await login.value
    }

    @Test func aDefaultFolderUnderAnotherNameHasNoButtonAndOneLoggingInAnOffOne() async throws {
        m.makeCodexAccount(".codex-secondary")
        m.makeCodexAccount(".codex-work")
        m.symlink(".codex", to: m.path(".codex-secondary"))
        let accounts = await m.restore().accounts
        let alias = try #require(accounts.first { $0.home == m.path(".codex-secondary") })
        let work = try #require(accounts.first { $0.name == "codex-work" })
        let removal = AccountRemoval(environment: m.environment)

        #expect(!alias.isDefault)
        #expect(!removal.offersRemoval(alias))
        #expect(removal.offersRemoval(work))
        #expect(!removal.mayRemove(work, loginFolder: work.home))
    }

    @Test func theScreensLoginFolderInsideAnAccountBlocksIt() async throws {
        m.makeCodexAccount(".codex-outer")
        let outer = try #require(await m.restore().accounts.first { $0.name == "codex-outer" })
        let removal = AccountRemoval(environment: m.environment)

        #expect(!removal.mayRemove(outer, loginFolder: m.path(".codex-outer/inner")))
        #expect(removal.mayRemove(outer, loginFolder: m.path(".codex-outerx")))
    }
}
