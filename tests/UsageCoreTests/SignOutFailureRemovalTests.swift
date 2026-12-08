import Foundation
import Testing
@testable import UsageCore

/// After the sign-out (app-login spec 4.5, 4.12-2–4, AC-4, AC-5): a sign-out
/// that failed changes nothing and offers "로그아웃 없이 제거", which moves the
/// folder to the Trash without running a CLI and forgets the Account; a
/// sign-out that worked followed by a Trash that failed still forgets the
/// Account, its folder left in the home with no login. Every CLI is
/// `FakeSignOutCLI`; nothing here touches the real Trash, Keychain or a CLI.
@Suite(.timeLimit(.minutes(1))) struct SignOutFailureRemovalTests {
    let machine = FakeMachine()
    let cli: FakeSignOutCLI

    init() {
        cli = FakeSignOutCLI(machine)
        cli.install()
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeClaudeAccount(".claude-sub", token: "sub")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.makeCodexAccount(".codex-work", token: "work")
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "sub", body: MultiAccountTests.claudeWeekly(92))
        machine.http.reply(to: Codex.usageURL, bearer: "cx", body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Codex.usageURL, bearer: "work", body: Fixture.capturedBody("codex-usage-1.json"))
    }

    var store: SettingsStore { SettingsStore(environment: machine.environment) }
    var removal: AccountRemoval { AccountRemoval(environment: machine.environment) }

    func account(_ snapshot: Snapshot, _ name: String) throws -> AccountSnapshot {
        try #require(snapshot.accounts.first { $0.name == name })
    }

    /// Every setting an Account has: name, badge, hidden, a model limit off,
    /// and a place in the order.
    func setEverything(for id: String) throws {
        try store.update {
            $0.setName("spare", for: id)
            $0.setBadge("S", for: id)
            $0.setShown(false, for: id)
            $0.setModelLimit("seven_day_fable", on: false, for: id)
        }
        #expect(store.load().accounts[id] != nil)
        #expect(store.load().order.contains(id))
    }

    // MARK: a sign-out that failed, then "로그아웃 없이 제거"

    @Test func everyFailedSignOutOffersRemovalWithoutSignOutAndChangesNothing() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let sub = try account(await engine.refresh(), "claude-sub")
        try setEverything(for: sub.id)
        let before = store.load()
        let trash = FakeTrash()
        let behaviors: [FakeSignOutCLI.Behavior] = [.leavesLogin, .exits(1), .timesOut, .cannotStart]

        for behavior in behaviors {
            cli.behavior = behavior
            let result = await removal.remove(sub, trasher: trash)

            #expect(result.failureText == "로그아웃하지 못했어요")
            #expect(result.offersRemovalWithoutSignOut)
        }

        #expect(trash.trashed.isEmpty)
        #expect(store.load() == before)
        #expect(FileManager.default.fileExists(atPath: sub.home + "/.credentials.json"))
    }

    @Test func theSecondButtonIsNamedByTheAccountsSpokenName() {
        #expect(RemovalConfirmation.removeWithoutSignOutTitle == "로그아웃 없이 제거")
        #expect(RemovalConfirmation.removeWithoutSignOutName("claude-sub") == "claude-sub 로그아웃 없이 제거")
    }

    @Test func onlyAFailedSignOutOffersRemovalWithoutSignOut() {
        let failed: [RemovalResult] = [.signOutFailed(.noCommand), .signOutFailed(.unconfirmed("keychain blocked"))]
        #expect(failed.allSatisfy { $0.offersRemovalWithoutSignOut && $0.failureText == "로그아웃하지 못했어요" })
        let others: [RemovalResult] = [.removed, .signedOutNotMoved, .trashFailed, .saveFailed, .notRemovable, .loggingIn]
        #expect(others.allSatisfy { !$0.offersRemovalWithoutSignOut })
    }

    @Test func removalWithoutSignOutMovesTheFolderRunsNoCLIAndForgetsTheAccount() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        let sub = try account(snapshot, "claude-sub")
        let work = try account(snapshot, "codex-work")
        for target in [sub, work] { try setEverything(for: target.id) }
        cli.behavior = .exits(1)
        for target in [sub, work] { _ = await removal.remove(target, trasher: FakeTrash()) }
        let trash = FakeTrash(bin: machine.root + "/Trash")

        for target in [sub, work] {
            #expect(removal.removeWithoutSignOut(target, trasher: trash) == .removed)
        }

        // Only the two failed sign-outs ran: none for the removal itself.
        #expect(cli.signOuts.count == 2)
        #expect(trash.trashed == [sub.home, work.home])
        // The login goes with the folder, untouched.
        #expect(FileManager.default.fileExists(atPath: machine.root + "/Trash/.claude-sub/.credentials.json"))
        #expect(FileManager.default.fileExists(atPath: machine.root + "/Trash/.codex-work/auth.json"))
        let settings = store.load()
        for target in [sub, work] {
            #expect(settings.accounts[target.id] == nil)
            #expect(!settings.order.contains(target.id))
            #expect(!FileManager.default.fileExists(atPath: target.home))
        }
        #expect(settings.removedFolders.isEmpty)
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "codex"])
    }

    @Test func removalWithoutSignOutLeavesAKeychainLoginAsItIs() async throws {
        machine.makeKeychainClaudeAccount(".claude-key", token: "key")
        machine.http.reply(to: Claude.usageURL, bearer: "key", body: MultiAccountTests.claudeWeekly(40))
        let key = try account(await UsageEngine(environment: machine.environment).refresh(), "claude-key")
        let item = ClaudeKeychainService.name(home: key.home, homeDirectory: machine.home)
        let trash = FakeTrash(bin: machine.root + "/Trash")

        #expect(removal.removeWithoutSignOut(key, trasher: trash) == .removed)

        #expect(cli.signOuts.isEmpty)
        #expect(machine.keychain.items[item] != nil)
        #expect(trash.trashed == [key.home])
        #expect(store.load().accounts[key.id] == nil)
        #expect(machine.writesUnderHome.isEmpty)
    }

    @Test func removalWithoutSignOutWhoseTrashFailsChangesNothing() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let sub = try account(await engine.refresh(), "claude-sub")
        try setEverything(for: sub.id)
        let before = store.load()
        let trash = FakeTrash(failing: true)

        let result = removal.removeWithoutSignOut(sub, trasher: trash)

        #expect(result == .trashFailed)
        #expect(result.failureText == "휴지통으로 옮기지 못했어요")
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed == [sub.home])
        #expect(store.load() == before)
        #expect(FileManager.default.fileExists(atPath: sub.home + "/.credentials.json"))
        #expect(await engine.rediscover().accounts.map(\.name).contains("spare"))
    }

    @Test func removalWithoutSignOutOfAFolderThatStaysOnlyForgetsIt() async throws {
        machine.makeCodexAccount("Backups/linked", token: "work")
        machine.symlink(".codex-linked", to: machine.path("Backups/linked"))
        let engine = UsageEngine(environment: machine.environment)
        let linked = try account(await engine.refresh(), "codex-linked")
        let trash = FakeTrash()

        #expect(removal.removeWithoutSignOut(linked, trasher: trash) == .removed)

        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed.isEmpty)
        #expect(store.load().removedFolders == [machine.files.resolvingSymlinks(inPath: linked.home)])
        #expect(!(await engine.rediscover().accounts.map(\.name)).contains("codex-linked"))
    }

    @Test func aDefaultAccountIsNeverTakenOffWithoutASignOutEither() async throws {
        let main = try account(await UsageEngine(environment: machine.environment).refresh(), "claude")
        let trash = FakeTrash()

        #expect(removal.removeWithoutSignOut(main, trasher: trash) == .notRemovable)
        #expect(trash.trashed.isEmpty)
    }

    // MARK: signed out, not moved

    @Test func aSignOutThatWorkedThenATrashThatFailedForgetsTheAccountAndKeepsTheFolder() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        let sub = try account(snapshot, "claude-sub")
        let work = try account(snapshot, "codex-work")
        for target in [sub, work] { try setEverything(for: target.id) }
        let trash = FakeTrash(failing: true)

        for target in [sub, work] {
            let result = await removal.remove(target, trasher: trash)

            #expect(result == .signedOutNotMoved)
            #expect(result.failureText == "로그아웃은 됐지만 휴지통으로 옮기지 못했어요")
        }

        #expect(cli.signOuts.count == 2)
        #expect(trash.trashed == [sub.home, work.home])
        let settings = store.load()
        for target in [sub, work] {
            #expect(settings.accounts[target.id] == nil)
            #expect(!settings.order.contains(target.id))
            #expect(FileManager.default.fileExists(atPath: target.home))
        }
        #expect(!FileManager.default.fileExists(atPath: sub.home + "/.credentials.json"))
        #expect(!FileManager.default.fileExists(atPath: work.home + "/auth.json"))
        // The folders stay but hold no login, so discovery passes them by itself.
        #expect(settings.removedFolders.isEmpty)
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "codex"])
    }

    @Test func anAddedFolderSignedOutButNotMovedLeavesTheAddedList() async throws {
        machine.makeCodexAccount("Backups/codex-kept", token: "kept")
        machine.http.reply(to: Codex.usageURL, bearer: "kept", body: Fixture.capturedBody("codex-usage-2.json"))
        let kept = machine.path("Backups/codex-kept")
        try store.update { $0.addFolder(kept) }
        let engine = UsageEngine(environment: machine.environment)
        let account = try account(await engine.refresh(), "codex-kept")

        let result = await removal.remove(account, trasher: FakeTrash(failing: true))

        #expect(result == .signedOutNotMoved)
        let settings = store.load()
        #expect(settings.addedFolders.isEmpty)
        #expect(settings.removedFolders.isEmpty)
        #expect(FileManager.default.fileExists(atPath: kept))
        #expect(!(await engine.rediscover().accounts.map(\.name)).contains("codex-kept"))
    }
}
