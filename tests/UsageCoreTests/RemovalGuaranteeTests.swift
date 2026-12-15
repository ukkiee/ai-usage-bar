import Foundation
import Testing
@testable import UsageCore

/// "Remove Account" kept to what was checked:
/// a folder a login runs in is never moved, an Account taken off stays off
/// through a discovery that overlapped the removal or could not list the home,
/// a folder picked again comes back and is read at once, and a login that
/// worked brings its folder back even when the settings could not be saved.
/// A folder kept in place is a link (`keptCodex`); where a test needs its
/// login to stay, it is taken off with "Remove Without Signing Out", which forgets
/// such a folder without a sign-out. Every CLI is `FakeSignOutCLI`; nothing here touches the real
/// Trash, Keychain or a CLI.
@Suite(.timeLimit(.minutes(1))) struct RemovalGuaranteeTests {
    let m = FakeMachine()
    let cli: FakeSignOutCLI

    init() {
        cli = FakeSignOutCLI(m)
        cli.install()
    }

    /// A found Codex Account at `<home>/name` that is a link to a folder kept
    /// elsewhere in the home, so it is forgotten and stays where it is.
    @discardableResult
    func keptCodex(_ name: String, token: String? = nil) -> String {
        m.makeCodexAccount("Backups/" + name, token: token)
        m.symlink(name, to: m.path("Backups/" + name))
        return m.path(name)
    }

    var store: SettingsStore { SettingsStore(environment: m.environment) }
    var removal: AccountRemoval { AccountRemoval(environment: m.environment) }

    func usageRequests(bearer: String) -> Int {
        m.http.requests.filter { $0.url.absoluteString == Codex.usageURL && $0.headers["Authorization"] == "Bearer " + bearer }.count
    }

    // MARK: a login running in the folder

    @Test func aFolderALoginRunsInIsNeitherMovedNorForgotten() async throws {
        m.installCommand("codex", in: "/opt/homebrew/bin")
        m.makeCodexAccount(".codex-new", token: "new")
        m.makeCodexAccount(".codex-work", token: "work")
        let terminals = FakeLoginTerminal(clock: m.clock)
        terminals.hangs = true
        var env = m.environment
        env.terminals = terminals
        let snapshot = await UsageEngine(environment: env).restore()
        let new = try #require(snapshot.accounts.first { $0.name == "codex-new" })
        let work = try #require(snapshot.accounts.first { $0.name == "codex-work" })
        let loginCLI = CLILogin(environment: env), home = new.home
        let login = Task { await loginCLI.run(.codex, home: home) }
        defer { login.cancel() }
        try await m.waitUntil("the login's CLI started") { terminals.requests.count == 1 }
        let before = store.load()
        let trash = FakeTrash()

        #expect(await AccountRemoval(environment: env).remove(new, trasher: trash) == .loggingIn)
        #expect(trash.trashed.isEmpty)
        #expect(store.load() == before)
        #expect(cli.signOuts.isEmpty)
        #expect(await AccountRemoval(environment: env).remove(work, trasher: trash) == .removed)
        #expect(trash.trashed == [work.home])
        login.cancel()
        _ = await login.value
    }

    @Test func theScreenAndTheRemovalAskTheSameLoginFolder() async throws {
        m.makeCodexAccount(".codex-new")
        m.makeCodexAccount(".codex-work")
        m.symlink(".codex-alias", to: m.path(".codex-new"))
        let accounts = await m.restore().accounts
        let new = try #require(accounts.first { $0.name == "codex-new" })
        let work = try #require(accounts.first { $0.name == "codex-work" })
        let folder = AccountRemoval.loginFolder(running: .newAccount, newAccountFolder: m.path(".codex-alias"), accounts: accounts)

        #expect(!removal.mayRemove(new, loginFolder: folder))
        #expect(removal.mayRemove(work, loginFolder: folder))
        #expect(await removal.remove(new, trasher: FakeTrash(), loginFolder: folder) == .loggingIn)
        #expect(AccountRemoval.loginFolder(running: .relogin(work.id), newAccountFolder: nil, accounts: accounts) == work.home)
        #expect(!removal.mayRemove(work, loginFolder: work.home))
        #expect(AccountRemoval.loginFolder(running: nil, newAccountFolder: m.path(".codex-alias"), accounts: accounts) == nil)
    }

    @Test func aDefaultFolderUnderAnotherNameOffersNoRemoval() async throws {
        m.makeCodexAccount(".codex-secondary")
        m.symlink(".codex", to: m.path(".codex-secondary"))
        let account = try #require(await m.restore().accounts.first)
        let trash = FakeTrash()

        #expect(!removal.mayRemove(account, loginFolder: nil))
        #expect(await removal.remove(account, trasher: trash) == .notRemovable)
        #expect(trash.trashed.isEmpty)
        #expect(cli.signOuts.isEmpty)
    }

    // MARK: what is moved to the Trash

    @Test func aFileInTheCheckedFolderPlaceIsNotMoved() async throws {
        m.makeCodexAccount(".codex-spare")
        let account = try #require(await m.restore().accounts.first)
        #expect(removal.confirmation(for: account).trashLock == nil)
        try FileManager.default.moveItem(atPath: account.home, toPath: m.path("kept"))
        try Data("ordinary file".utf8).write(to: URL(fileURLWithPath: account.home))
        let before = store.load()
        let trash = FakeTrash()

        #expect(await removal.remove(account, trasher: trash) == .trashFailed)
        #expect(trash.trashed.isEmpty)
        #expect(store.load() == before)
        // Asked before the sign-out: nothing that may not be moved is signed out.
        #expect(cli.signOuts.isEmpty)
    }

    // MARK: staying off

    @Test func aRemovalWhileTheHomeCannotBeListedStaysOff() async throws {
        keptCodex(".codex-test")
        let account = try #require(await UsageEngine(environment: m.environment).restore().accounts.first)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o111], ofItemAtPath: m.home)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: m.home) }
        try #require((try? fm.contentsOfDirectory(atPath: m.home)) == nil)

        let result = removal.removeWithoutSignOut(account, trasher: FakeTrash())
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: m.home)

        #expect(result == .removed)
        #expect(await UsageEngine(environment: m.environment).restore().accounts.isEmpty)
    }

    @Test(.holdsAThread) func aDiscoveryUnderwayDuringTheRemovalLeavesNoOrderOrRow() async throws {
        m.makeClaudeAccount("Backups/.claude-sub")
        m.symlink(".claude-sub", to: m.path("Backups/.claude-sub"))
        var env = m.environment
        let key = KeychainThatActsFirst(m.keychain), gate = Gate()
        env.keychain = key
        let engine = UsageEngine(environment: env)
        let account = try #require(await engine.restore().accounts.first)
        key.beforeNextRead { gate.hold() }
        let underway = Task { await engine.refresh() }
        defer { gate.open() }
        try await m.waitUntil("the discovery is reading the login") { gate.reached }

        #expect(await AccountRemoval(environment: env).remove(account, trasher: FakeTrash()) == .removed)
        gate.open()
        let ended = await underway.value
        let again = await engine.rediscover()

        #expect(!ended.accounts.contains { $0.id == account.id })
        #expect(again.accounts.isEmpty)
        #expect(!store.load().order.contains(account.id))
    }

    // MARK: picked again

    @Test func aFolderPickedAgainUnderTheOtherServicesNameComesBack() async throws {
        let path = keptCodex(".claude-spare", token: "spare")
        m.http.reply(to: Codex.usageURL, bearer: "spare", body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: m.environment)
        let creation = AccountCreation(environment: m.environment)
        #expect(await creation.checkExistingFolder(path, accounts: [], settings: store.load()) == .accepted(.codex))
        try store.update { removal.bringBack(path, as: .codex, in: &$0) }
        let account = try #require(await engine.restore().accounts.first { $0.id == path })
        #expect(removal.removeWithoutSignOut(account, trasher: FakeTrash()) == .removed)
        let gone = await engine.rediscover()
        #expect(gone.accounts.isEmpty)

        #expect(await creation.checkExistingFolder(path, accounts: gone.accounts, settings: store.load()) == .accepted(.codex))
        try store.update { removal.bringBack(path, as: .codex, in: &$0) }
        let back = await engine.rediscover(reading: path)

        #expect(back.accounts.count == 1)
        #expect(usageRequests(bearer: "spare") == 1)
    }

    @Test func theRealFolderPickedAgainReadsTheAccountDiscoveryKeeps() async throws {
        m.makeCodexAccount("stored", token: "alias")
        let real = m.path("stored")
        m.symlink(".codex-spare", to: real)
        m.http.reply(to: Codex.usageURL, bearer: "alias", body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: m.environment)
        let account = try #require(await engine.restore().accounts.first)
        #expect(removal.removeWithoutSignOut(account, trasher: FakeTrash()) == .removed)
        let gone = await engine.rediscover()
        #expect(await AccountCreation(environment: m.environment).checkExistingFolder(real, accounts: gone.accounts, settings: store.load()) == .accepted(.codex))

        try store.update { removal.bringBack(real, as: .codex, in: &$0) }
        let back = await engine.rediscover(reading: real)

        #expect(back.accounts.count == 1)
        #expect(usageRequests(bearer: "alias") == 1)
    }

    // MARK: a login that worked

    @Test func aLoginThatWorkedWhileTheSettingsCannotBeSavedStillBringsTheFolderBack() async throws {
        let path = keptCodex(".codex-2", token: "two")
        m.http.reply(to: Codex.usageURL, bearer: "two", body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: m.environment)
        let account = try #require(await engine.restore().accounts.first)
        #expect(removal.removeWithoutSignOut(account, trasher: FakeTrash()) == .removed)
        #expect(await engine.rediscover().accounts.isEmpty)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: m.state)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: m.state) }

        #expect(throws: (any Error).self) { try removal.afterLogin(.loggedIn, home: path) }
        let shown = await engine.rediscover(reading: path)

        #expect(shown.accounts.map(\.id) == [path])
        #expect(usageRequests(bearer: "two") == 1)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: m.state)
        _ = await engine.refresh()
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.path))) as? [String: Any]
        #expect((saved?["removedFolders"] as? [String] ?? []).isEmpty)
    }

    @Test func aRemovalAfterAnUnsavedLoginStaysOff() async throws {
        let path = keptCodex(".codex-2")
        let engine = UsageEngine(environment: m.environment)
        let account = try #require(await engine.restore().accounts.first)
        #expect(removal.removeWithoutSignOut(account, trasher: FakeTrash()) == .removed)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: m.state)
        _ = try? removal.afterLogin(.loggedIn, home: path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: m.state)
        let back = try #require(await engine.rediscover().accounts.first)

        #expect(await removal.remove(back, trasher: FakeTrash()) == .removed)

        #expect(await engine.rediscover().accounts.isEmpty)
        #expect(await UsageEngine(environment: m.environment).restore().accounts.isEmpty)
    }

    // MARK: A removal is not a hide-and-show

    /// The shown Account's read is held; the hidden one is taken off (or shown
    /// again) meanwhile; then the refresh ends and a discovery follows.
    /// `keptInPlace`: the hidden one is a link, forgotten where it is with
    /// its login left ("Remove Without Signing Out").
    func shownRequests(keptInPlace: Bool = false, during change: (AccountSnapshot) async throws -> Void) async throws -> Int {
        m.makeCodexAccount(".codex", token: "shown")
        if keptInPlace { keptCodex(".codex-spare", token: "hidden") } else { m.makeCodexAccount(".codex-spare", token: "hidden") }
        m.http.reply(to: Codex.usageURL, bearer: "shown", body: Fixture.capturedBody("codex-usage-1.json"))
        m.http.reply(to: Codex.usageURL, bearer: "hidden", body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: m.environment)
        try store.update { $0.setShown(false, for: m.path(".codex-spare")) }
        let hidden = try #require(await engine.restore().accounts.first { $0.isHidden })
        m.http.holdReplies()
        defer { m.http.releaseReplies() }
        let run = Task { await engine.refresh() }
        try await m.waitUntil("the shown account's request is out") { m.http.heldCount == 1 }
        try await change(hidden)
        let settled = Task { await engine.settingsChanged() }
        let again = Task { await engine.rediscover() }
        m.http.releaseReplies()
        _ = await run.value
        _ = await settled.value
        _ = await again.value
        return usageRequests(bearer: "shown")
    }

    @Test func aHiddenAccountTakenOffDuringARefreshAddsNoRound() async throws {
        let calls = try await shownRequests(keptInPlace: true) { hidden in
            #expect(removal.removeWithoutSignOut(hidden, trasher: FakeTrash()) == .removed)
        }
        #expect(calls == 1)
        #expect(usageRequests(bearer: "hidden") == 0)
    }

    @Test func aHiddenAccountMovedToTheTrashDuringARefreshAddsNoRound() async throws {
        let bin = m.path("Bin")
        let calls = try await shownRequests { hidden in
            #expect(await removal.remove(hidden, trasher: FakeTrash(bin: bin)) == .removed)
        }
        #expect(calls == 1)
        #expect(usageRequests(bearer: "hidden") == 0)
    }

    @Test func aHiddenAccountShownAgainDuringARefreshStillAddsItsRound() async throws {
        let calls = try await shownRequests { hidden in
            try store.update { $0.setShown(true, for: hidden.id) }
        }
        #expect(calls == 2)
        #expect(usageRequests(bearer: "hidden") == 1)
    }
}
