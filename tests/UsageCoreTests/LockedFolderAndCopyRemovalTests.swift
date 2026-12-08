import Foundation
import Testing
@testable import UsageCore

/// "계정 제거" of a folder that may not go to the Trash and of a copy
/// (app-login spec 4.2, 4.6, 4.7, AC-1, AC-6, AC-7): the card's line for each
/// case, a kept folder signed out and forgotten where it is, and a copy, or
/// an Account that cannot be told apart from one, never signed out. Every CLI
/// is `FakeSignOutCLI`; nothing here touches the real Trash, Keychain or a CLI.
@Suite(.timeLimit(.minutes(1))) struct LockedFolderAndCopyRemovalTests {
    let machine = FakeMachine()
    let cli: FakeSignOutCLI

    init() {
        cli = FakeSignOutCLI(machine)
        cli.install()
        machine.makeCodexAccount(".codex", token: "cx")
        machine.makeCodexAccount(".codex-work", token: "work", refreshToken: "work-refresh")
    }

    var store: SettingsStore { SettingsStore(environment: machine.environment) }
    var removal: AccountRemoval { AccountRemoval(environment: machine.environment) }
    var copyRecord: String { machine.state + "/login-copies.json" }

    func account(_ snapshot: Snapshot, _ name: String) throws -> AccountSnapshot {
        try #require(snapshot.accounts.first { $0.name == name })
    }

    func real(_ path: String) -> String { machine.files.resolvingSymlinks(inPath: path) }

    func setMode(_ mode: Int, _ path: String) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    /// A found Codex Account whose folder is a link to one kept elsewhere in the home.
    func addLinkedCodex(_ name: String = ".codex-linked", refreshToken: String = "linked-refresh") -> String {
        machine.makeCodexAccount("Backups/" + name, token: "linked", refreshToken: refreshToken)
        machine.symlink(name, to: machine.path("Backups/" + name))
        return machine.path(name)
    }

    /// A Codex login outside the home, added by hand.
    func addOutsideCodex() throws -> String {
        let outside = machine.root + "/elsewhere/codex-out"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        machine.writeJSON(Codex.auth(token: "out", refreshToken: "out-refresh", accountID: "out"), to: outside + "/auth.json")
        try store.update { $0.addFolder(outside) }
        return outside
    }

    /// The home itself holding a Codex login, added by hand.
    func addHomeAsCodex() throws -> String {
        machine.writeJSON(Codex.auth(token: "home", refreshToken: "home-refresh", accountID: "home"), to: machine.home + "/auth.json")
        try store.update { $0.addFolder(machine.home) }
        return machine.home
    }

    func holdsCodexLogin(_ home: String) -> Bool {
        FileManager.default.fileExists(atPath: home + "/auth.json")
    }

    // MARK: the card's line (AC-1)

    @Test func theCardSaysForEachCaseWhatRemovalDoes() async throws {
        let linked = addLinkedCodex()
        let outside = try addOutsideCodex()
        let home = try addHomeAsCodex()
        machine.makeCodexAccount(".codex-copy", token: "copy", refreshToken: "work-refresh")
        _ = addLinkedCodex(".codex-copylink", refreshToken: "work-refresh")
        let snapshot = await UsageEngine(environment: machine.environment).restore()
        let notes = Dictionary(uniqueKeysWithValues: snapshot.accounts.filter { !$0.isDefault }.map { ($0.home, removal.confirmation(for: $0).note) })
        let signsOut = Dictionary(uniqueKeysWithValues: snapshot.accounts.filter { !$0.isDefault }.map { ($0.home, removal.confirmation(for: $0).signsOut) })

        #expect(notes[linked] == "로그아웃돼요. 링크된 폴더라 휴지통으로 옮기지 않아요.")
        #expect(notes[outside] == "로그아웃돼요. 홈 폴더 밖이라 휴지통으로 옮기지 않아요.")
        #expect(notes[home] == "로그아웃돼요. 이 폴더는 휴지통으로 옮기지 않아요.")
        #expect(notes[machine.path(".codex-copy")] == "다른 계정과 같은 로그인 사본이라 로그아웃하지 않아요. 폴더만 휴지통으로 옮겨요.")
        #expect(notes[machine.path(".codex-copylink")] == "다른 계정과 같은 로그인 사본이라 로그아웃하지 않아요. 링크된 폴더라 휴지통으로 옮기지 않아요.")
        #expect(signsOut[linked] == true && signsOut[outside] == true && signsOut[home] == true)
        #expect(signsOut[machine.path(".codex-copy")] == false && signsOut[machine.path(".codex-copylink")] == false)
    }

    @Test func aPlainFolderStillSaysItIsSignedOutAndMoved() async throws {
        let work = try account(await UsageEngine(environment: machine.environment).restore(), "codex-work")
        let card = removal.confirmation(for: work)

        #expect(card.note == "로그아웃되고, 폴더는 휴지통으로 옮겨요.")
        #expect(card.signsOut)
    }

    // MARK: a folder that stays (AC-6)

    @Test func aKeptFolderIsSignedOutAndForgottenWhereItIs() async throws {
        let linked = addLinkedCodex()
        let outside = try addOutsideCodex()
        let home = try addHomeAsCodex()
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.restore()
        let trash = FakeTrash()

        for path in [linked, outside, home] {
            let kept = try #require(snapshot.accounts.first { $0.home == path })
            try store.update { $0.setName("spare", for: kept.id); $0.setShown(false, for: kept.id) }
            let runs = cli.signOuts.count

            let result = await removal.remove(kept, trasher: trash)

            #expect(result == .removed, "\(path)")
            #expect(result.forgetsAccount)
            #expect(cli.signOuts.count == runs + 1, "signed out once: \(path)")
            #expect(cli.signOuts.last?.environment?["CODEX_HOME"] == path, "the home as written")
            #expect(!holdsCodexLogin(path), "the CLI took the login: \(path)")
            #expect(FileManager.default.fileExists(atPath: path), "the folder stays: \(path)")
            #expect(store.load().accounts[kept.id] == nil)
            #expect(!store.load().order.contains(kept.id))
        }
        #expect(trash.trashed.isEmpty)
        let settings = store.load()
        #expect(settings.removedFolders == [real(linked)], "only the found one is remembered")
        #expect(settings.addedFolders.isEmpty)
        #expect(await engine.rediscover().accounts.map(\.name) == ["codex", "codex-work"])
    }

    @Test func aKeptFolderWhoseSignOutFailsChangesNothingAndIsThenOnlyForgotten() async throws {
        let linked = addLinkedCodex()
        let engine = UsageEngine(environment: machine.environment)
        let kept = try account(await engine.restore(), "codex-linked")
        cli.behavior = .leavesLogin
        let before = store.load()
        let trash = FakeTrash()

        let failed = await removal.remove(kept, trasher: trash)

        #expect(failed == .signOutFailed(.loginRemains))
        #expect(failed.offersRemovalWithoutSignOut)
        #expect(store.load() == before)
        #expect(holdsCodexLogin(linked))

        let taken = removal.removeWithoutSignOut(kept, trasher: trash)

        #expect(taken == .removed)
        #expect(cli.signOuts.count == 1, "no second sign-out")
        #expect(trash.trashed.isEmpty)
        #expect(holdsCodexLogin(linked), "its login stays")
        #expect(store.load().removedFolders == [real(linked)])
        #expect(!(await engine.rediscover().accounts.map(\.name)).contains("codex-linked"))
    }

    // MARK: a copy (AC-7)

    @Test func aCopyIsNeverSignedOutAndGoesToTheTrash() async throws {
        machine.makeCodexAccount(".codex-copy", token: "copy", refreshToken: "work-refresh")
        let engine = UsageEngine(environment: machine.environment)
        let copy = try account(await engine.restore(), "codex-copy")
        try #require(copy.isCopy)
        let trash = FakeTrash()

        let result = await removal.remove(copy, trasher: trash)

        #expect(result == .removed)
        #expect(result.forgetsAccount)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed == [copy.home])
        #expect(holdsCodexLogin(machine.path(".codex-work")), "the other holder keeps its login")
        let settings = store.load()
        #expect(settings.removedFolders.isEmpty, "the folder is in the Trash")
        #expect(settings.accounts[copy.id] == nil)
    }

    @Test func aCopyWhoseTrashFailsChangesNothing() async throws {
        machine.makeCodexAccount(".codex-copy", token: "copy", refreshToken: "work-refresh")
        let copy = try account(await UsageEngine(environment: machine.environment).restore(), "codex-copy")
        let trash = FakeTrash(failing: true)
        let before = store.load()

        #expect(await removal.remove(copy, trasher: trash) == .trashFailed)
        #expect(cli.signOuts.isEmpty)
        #expect(store.load() == before)
    }

    @Test func aCopyInAFolderThatStaysIsOnlyForgotten() async throws {
        let linked = addLinkedCodex(".codex-copylink", refreshToken: "work-refresh")
        let engine = UsageEngine(environment: machine.environment)
        let copy = try account(await engine.restore(), "codex-copylink")
        try #require(copy.isCopy)
        let trash = FakeTrash()

        let result = await removal.remove(copy, trasher: trash)

        #expect(result == .removed)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed.isEmpty)
        #expect(holdsCodexLogin(linked))
        #expect(store.load().removedFolders == [real(linked)])
    }

    // MARK: not known to be no copy (AC-7, spec 4.7, 4.12-5)

    @Test func aCopyRecordThatCouldNotBeReadAtDiscoveryCountsAsACopy() async throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: copyRecord))
        setMode(0o000, copyRecord)
        defer { setMode(0o600, copyRecord) }
        let work = try account(await UsageEngine(environment: machine.environment).restore(), "codex-work")
        try #require(!work.isCopy, "no copy is known")
        let trash = FakeTrash()

        #expect(removal.confirmation(for: work).note == "다른 계정과 같은 로그인 사본이라 로그아웃하지 않아요. 폴더만 휴지통으로 옮겨요.")
        #expect(await removal.remove(work, trasher: trash) == .removed)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed == [work.home])
    }

    @Test func aCopyRecordThatCannotBeReadAtRemovalCountsAsACopy() async throws {
        let work = try account(await UsageEngine(environment: machine.environment).restore(), "codex-work")
        try #require(!work.isCopy)
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: copyRecord))
        setMode(0o000, copyRecord)
        defer { setMode(0o600, copyRecord) }
        let trash = FakeTrash()

        #expect(!removal.confirmation(for: work).signsOut)
        #expect(await removal.remove(work, trasher: trash) == .removed)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed == [work.home])
    }

    @Test func aLoginOfTheSameServiceThatCouldNotBeReadLeavesEveryOtherUnconfirmed() async throws {
        machine.makeFolder(".codex-broken")
        try Data("not json".utf8).write(to: URL(fileURLWithPath: machine.path(".codex-broken/auth.json")))
        machine.makeClaudeAccount(".claude-sub", token: "sub")
        let snapshot = await UsageEngine(environment: machine.environment).restore()
        let work = try account(snapshot, "codex-work")
        let sub = try account(snapshot, "claude-sub")
        let trash = FakeTrash()

        #expect(!removal.confirmation(for: work).signsOut, "the unread Codex login may be the same one")
        #expect(removal.confirmation(for: sub).signsOut, "a Codex file says nothing about a Claude login")
        #expect(await removal.remove(work, trasher: trash) == .removed)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed == [work.home])
    }

    @Test func anAccountWithNoRefreshTokenToCompareCountsAsACopy() async throws {
        machine.makeFolder(".codex-bare")
        machine.writeJSON(["tokens": ["access_token": "bare", "account_id": "bare"]], to: machine.path(".codex-bare/auth.json"))
        let snapshot = await UsageEngine(environment: machine.environment).restore()
        let bare = try account(snapshot, "codex-bare")
        let trash = FakeTrash()

        #expect(removal.confirmation(for: try account(snapshot, "codex-work")).signsOut, "every other login was compared")
        #expect(!removal.confirmation(for: bare).signsOut)
        #expect(await removal.remove(bare, trasher: trash) == .removed)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed == [bare.home])
    }

    @Test func anAccountWhoseOwnLoginCouldNotBeReadCountsAsACopy() async throws {
        machine.makeKeychainClaudeAccount(".claude-key", token: "key")
        let service = ClaudeKeychainService.name(home: machine.path(".claude-key"), homeDirectory: machine.home)
        let item = machine.keychain.items[service]
        machine.keychain.items[service] = .blocked
        let key = try account(await UsageEngine(environment: machine.environment).restore(), "claude-key")
        machine.keychain.items[service] = item
        let trash = FakeTrash()

        #expect(!removal.confirmation(for: key).signsOut)
        #expect(await removal.remove(key, trasher: trash) == .removed)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed == [key.home])
    }
}
