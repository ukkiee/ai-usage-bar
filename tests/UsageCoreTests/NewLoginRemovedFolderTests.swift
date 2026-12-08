import Foundation
import Testing
@testable import UsageCore

/// A login that worked in a folder taken off the list before brings that
/// folder back: it is no longer kept off ("뺀 폴더"), and the next discovery
/// finds the Account there (spec 4.15 removal line). A login that failed or
/// was cancelled changes nothing. Nothing here touches the real Trash.
@Suite(.timeLimit(.minutes(1))) struct NewLoginRemovedFolderTests {
    let machine = FakeMachine()

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        // A link: a folder that never goes to the Trash, so taking it off
        // without a sign-out keeps it in place, its login too, and remembers it.
        machine.makeClaudeAccount("Backups/.claude-sub", token: "sub")
        machine.symlink(".claude-sub", to: machine.path("Backups/.claude-sub"))
        machine.makeCodexAccount(".codex", token: "cx")
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "sub", body: MultiAccountTests.claudeWeekly(92))
        machine.http.reply(to: Codex.usageURL, bearer: "cx", body: Fixture.capturedBody("codex-usage-1.json"))
    }

    var store: SettingsStore { SettingsStore(environment: machine.environment) }
    var removal: AccountRemoval { AccountRemoval(environment: machine.environment) }

    /// claude-sub taken off with "로그아웃 없이 제거", its folder and login
    /// kept: its real path is a removed folder.
    func takeOffSub(_ engine: UsageEngine) async throws -> AccountSnapshot {
        let snapshot = await engine.refresh()
        let sub = try #require(snapshot.accounts.first { $0.name == "claude-sub" })
        #expect(removal.removeWithoutSignOut(sub, trasher: FakeTrash()) == .removed)
        #expect(store.load().removedFolders == [machine.files.resolvingSymlinks(inPath: sub.home)])
        return sub
    }

    @Test func aLoginThatWorkedTakesItsFolderOffTheRemovedFoldersAndDiscoveryFindsIt() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let sub = try await takeOffSub(engine)
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "codex"])

        #expect(try removal.afterLogin(.loggedIn, home: sub.home))

        let settings = store.load()
        #expect(settings.removedFolders.isEmpty)
        // Found in the home again, so it is not added by hand.
        #expect(settings.addedFolders.isEmpty)
        #expect(await engine.rediscover(reading: sub.home).accounts.map(\.name) == ["claude", "claude-sub", "codex"])
    }

    @Test func aLoginThatFailedOrWasCancelledLeavesTheRemovedFolders() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let sub = try await takeOffSub(engine)
        let before = try Data(contentsOf: URL(fileURLWithPath: store.path))
        let writes = machine.files.writes.count

        for outcome: CLILoginOutcome in [.cancelled, .commandMissing, .failed("로그인하지 못했어요 (종료 코드 1)")] {
            #expect(try !removal.afterLogin(outcome, home: sub.home))
        }

        #expect(try Data(contentsOf: URL(fileURLWithPath: store.path)) == before)
        #expect(machine.files.writes.count == writes)
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "codex"])
    }

    @Test func aLoginThatWorkedInAFolderNotRemovedWritesNothing() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        let sub = try #require(snapshot.accounts.first { $0.name == "claude-sub" })
        let writes = machine.files.writes.count

        #expect(try !removal.afterLogin(.loggedIn, home: sub.home))

        #expect(machine.files.writes.count == writes)
        #expect(store.load().addedFolders.isEmpty)
    }
}
