import Foundation
import Testing
@testable import UsageCore

/// "계정 제거" (spec 4.15 removal line, AC-42; app-login spec 4.2–4.5, AC-1–3):
/// which Accounts may be taken off, which folders may go to the Trash, the
/// sign-out through the Provider CLI before the Trash, what the settings hold
/// after a removal, the next discovery skipping it, the Trash double, and
/// bringing a folder back with "기존 폴더 추가…". Every CLI is
/// `FakeSignOutCLI`; nothing here touches the real Trash, Keychain or a CLI.
@Suite(.timeLimit(.minutes(1))) struct AccountRemovalTests {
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
        machine.http.reply(to: Codex.usageURL, bearer: "kept", body: Fixture.capturedBody("codex-usage-2.json"))
    }

    var store: SettingsStore { SettingsStore(environment: machine.environment) }
    var removal: AccountRemoval { AccountRemoval(environment: machine.environment) }

    func account(_ snapshot: Snapshot, _ name: String) throws -> AccountSnapshot {
        try #require(snapshot.accounts.first { $0.name == name })
    }

    func real(_ path: String) -> String { machine.files.resolvingSymlinks(inPath: path) }

    /// A Codex login kept outside the home's naming, added by hand.
    func addKeptCodex() throws -> String {
        machine.makeCodexAccount("Backups/codex-kept", token: "kept")
        let kept = machine.path("Backups/codex-kept")
        try store.update { $0.addFolder(kept) }
        return kept
    }

    /// A found Codex Account whose folder is a link to one kept elsewhere in
    /// the home: never moved to the Trash.
    func addLinkedCodex(_ name: String = ".codex-linked") {
        machine.makeCodexAccount("Backups/linked", token: "kept")
        machine.symlink(name, to: machine.path("Backups/linked"))
    }

    /// A Codex login outside the home, added by hand: never moved to the Trash.
    func addOutsideCodex() throws -> String {
        let outside = machine.root + "/elsewhere/codex-out"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        machine.writeJSON(Codex.auth(token: "kept", refreshToken: "kept-refresh", accountID: "out"), to: outside + "/auth.json")
        try store.update { $0.addFolder(outside) }
        return outside
    }

    /// The app itself wrote nothing under the home: no login file, no folder.
    /// A sign-out is the CLI's (`cli.signOuts`).
    func expectNoAppWriteUnderHome(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(machine.writesUnderHome.isEmpty, sourceLocation: sourceLocation)
    }

    // MARK: which Accounts may be taken off

    @Test func everyAccountButTheTwoDefaultsMayBeTakenOff() async throws {
        let kept = try addKeptCodex()
        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        let allowed = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.name, removal.mayRemove($0, loginFolder: nil)) })
        #expect(allowed == ["claude": false, "claude-sub": true, "codex": false, "codex-work": true, "codex-kept": true])
        let rows = SettingsModel(snapshot: snapshot, settings: store.load(), launchAtLogin: true, version: "0.1.0", homeDirectory: machine.home).accounts
        let shown = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0.info.canRemove) })
        #expect(shown == allowed)
        #expect(rows.contains { $0.id == kept && $0.info.canRemove })
    }

    @Test func anAccountLoggingInMayNotBeTakenOff() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let sub = try account(snapshot, "claude-sub")
        let work = try account(snapshot, "codex-work")

        let relogin = AccountRemoval.loginFolder(running: .relogin(sub.id), newAccountFolder: nil, accounts: snapshot.accounts)
        let newAccount = AccountRemoval.loginFolder(running: .newAccount, newAccountFolder: machine.path(".claude-new"), accounts: snapshot.accounts)
        #expect(!removal.mayRemove(sub, loginFolder: relogin))
        #expect(removal.mayRemove(work, loginFolder: relogin))
        #expect(removal.mayRemove(sub, loginFolder: newAccount))
    }

    // MARK: which folders may go to the Trash

    @Test func aPlainFolderUnderTheHomeMayGoToTheTrash() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(removal.trashRefusal(try account(snapshot, "claude-sub")) == nil)
        #expect(removal.trashRefusal(try account(snapshot, "codex-work")) == nil)
    }

    @Test func aLinkedFolderNeverGoesToTheTrash() async throws {
        machine.makeCodexAccount("Backups/linked", token: "kept")
        machine.symlink(".codex-linked", to: machine.path("Backups/linked"))
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let linked = try account(snapshot, "codex-linked")

        #expect(removal.trashRefusal(linked) == RemovalConfirmation.linkedNote)
        #expect(removal.confirmation(for: linked).trashLock == RemovalConfirmation.linkedNote)
    }

    @Test func aDefaultFolderTheHomeItselfAndAFolderOutsideTheHomeNeverGoToTheTrash() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let outside = machine.root + "/elsewhere/.codex-out"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        // A folder whose real path is a default home, reached by another name.
        machine.makeFolder("Backups")
        try FileManager.default.createSymbolicLink(atPath: machine.path("Backups/alias"), withDestinationPath: machine.path(".codex"))

        #expect(removal.trashRefusal(try account(snapshot, "claude")) != nil)
        #expect(removal.trashRefusal(try account(snapshot, "codex")) != nil)
        #expect(removal.trashRefusal(AccountSnapshot(provider: .codex, home: machine.home, name: "home", isDefault: false)) != nil)
        #expect(removal.trashRefusal(AccountSnapshot(provider: .codex, home: machine.home + "/", name: "home", isDefault: false)) != nil)
        #expect(removal.trashRefusal(AccountSnapshot(provider: .codex, home: outside, name: "codex-out", isDefault: false)) == RemovalConfirmation.outsideHomeNote)
        #expect(removal.trashRefusal(AccountSnapshot(provider: .codex, home: machine.path("Backups/alias/."), name: "alias", isDefault: false)) != nil)    }

    // MARK: the confirmation

    @Test func theConfirmationOfAPlainAccountSaysItSignsOutAndMovesTheFolder() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let sub = removal.confirmation(for: try account(snapshot, "claude-sub"))
        let work = removal.confirmation(for: try account(snapshot, "codex-work"))

        #expect(sub.title == "claude-sub 계정 제거")
        #expect(sub.note == "로그아웃되고, 폴더는 휴지통으로 옮겨요.")
        #expect(sub.trashLock == nil)
        #expect(sub.signsOut)
        #expect(work.title == "codex-work 계정 제거")
        #expect(work.note == "로그아웃되고, 폴더는 휴지통으로 옮겨요.")
        #expect(work.signsOut)
        #expect(RemovalConfirmation.cancelTitle == "취소")
        #expect(RemovalConfirmation.removeTitle == "제거")
        #expect(RemovalConfirmation.signingOut == "로그아웃하는 중…")
        #expect(RemovalConfirmation.signOutFailed == "로그아웃하지 못했어요")
    }

    @Test func aCopyOrAFolderThatStaysIsNotSignedOut() async throws {
        addLinkedCodex()
        machine.makeCodexAccount(".codex-copy", token: "work", refreshToken: "work-refresh")
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let linked = removal.confirmation(for: try account(snapshot, "codex-linked"))
        let copy = removal.confirmation(for: try account(snapshot, "codex-copy"))

        #expect(linked.note == nil)
        #expect(linked.trashLock == "링크된 폴더라 휴지통으로 옮기지 않아요.")
        #expect(!linked.signsOut)
        #expect(copy.note == "다른 계정과 같은 로그인 사본이라 로그아웃하지 않아요.")
        #expect(copy.trashLock == nil)
        #expect(!copy.signsOut)
    }

    @Test func theScreenButtonAndItsNamesSayRemoveTheAccount() {
        #expect(RemovalConfirmation.openTitle == "계정 제거")
        #expect(RemovalConfirmation.openName("claude-sub") == "claude-sub 계정 제거")
        #expect(RemovalConfirmation.removeName("claude-sub") == "claude-sub 제거")
        #expect(RemovalConfirmation.notRemovable == "기본 계정은 제거할 수 없어요")
    }

    @Test func cancellingChangesNothing() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        try store.update { $0.setShown(false, for: machine.path(".claude-sub")) }
        let before = try Data(contentsOf: URL(fileURLWithPath: store.path))
        let writes = machine.files.writes.count
        let trash = FakeTrash()

        _ = removal.confirmation(for: try account(snapshot, "claude-sub"))

        #expect(try Data(contentsOf: URL(fileURLWithPath: store.path)) == before)
        #expect(machine.files.writes.count == writes)
        #expect(trash.trashed.isEmpty)
        #expect(cli.signOuts.isEmpty)
        expectNoAppWriteUnderHome()
    }

    // MARK: signed out, then to the Trash, then forgotten

    @Test func aKeychainClaudeAccountIsSignedOutMovedAndForgotten() async throws {
        machine.makeKeychainClaudeAccount(".claude-key", token: "key")
        machine.http.reply(to: Claude.usageURL, bearer: "key", body: MultiAccountTests.claudeWeekly(40))
        let engine = UsageEngine(environment: machine.environment)
        let key = try account(await engine.refresh(), "claude-key")
        let item = ClaudeKeychainService.name(home: key.home, homeDirectory: machine.home)
        try store.update { $0.setName("spare", for: key.id); $0.setBadge("S", for: key.id) }
        let trash = FakeTrash(bin: machine.root + "/Trash")

        let result = await removal.remove(key, trasher: trash)

        #expect(result == .removed)
        let request = try #require(cli.signOuts.only)
        #expect(request.arguments == ["auth", "logout"])
        #expect(request.environment?["CLAUDE_CONFIG_DIR"] == key.home)
        #expect(request.timeout == 30)
        #expect(machine.keychain.items[item] == nil)
        #expect(trash.trashed == [key.home])
        #expect(!FileManager.default.fileExists(atPath: key.home))
        let settings = store.load()
        #expect(settings.accounts[key.id] == nil)
        #expect(!settings.order.contains(key.id))
        // Gone from disk, so nothing to skip: a new folder of that name is found.
        #expect(settings.removedFolders.isEmpty)
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
        expectNoAppWriteUnderHome()
    }

    @Test func aCodexAccountIsSignedOutMovedOnceAndForgotten() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let work = try account(await engine.refresh(), "codex-work")
        let trash = FakeTrash(bin: machine.root + "/Trash")

        let result = await removal.remove(work, trasher: trash)

        #expect(result == .removed)
        let request = try #require(cli.signOuts.only)
        #expect(request.arguments == ["logout"])
        #expect(request.environment?["CODEX_HOME"] == work.home)
        #expect(trash.trashed == [work.id])
        #expect(!FileManager.default.fileExists(atPath: machine.root + "/Trash/.codex-work/auth.json"))
        #expect(FileManager.default.fileExists(atPath: machine.root + "/Trash/.codex-work"))
        let settings = store.load()
        #expect(settings.removedFolders.isEmpty)
        #expect(!settings.order.contains(work.id))
        #expect(settings.accounts[work.id] == nil)
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "claude-sub", "codex"])
        expectNoAppWriteUnderHome()
    }

    @Test func takingOffAnAddedFolderSignsItOutAndDropsItFromTheAddedList() async throws {
        let kept = try addKeptCodex()
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        try store.update { $0.setName("my backup", for: kept) }
        let trash = FakeTrash(bin: machine.root + "/Trash")

        let result = await removal.remove(try account(snapshot, "codex-kept"), trasher: trash)

        #expect(result == .removed)
        #expect(cli.signOuts.only?.environment?["CODEX_HOME"] == kept)
        #expect(trash.trashed == [kept])
        let settings = store.load()
        #expect(settings.addedFolders.isEmpty)
        #expect(settings.removedFolders.isEmpty)
        #expect(settings.accounts[kept] == nil)
        #expect(!settings.order.contains(kept))
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
    }

    // MARK: a sign-out that fails

    @Test func aSignOutThatFailsChangesNothingWhateverTheReason() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        let sub = try account(snapshot, "claude-sub")
        let work = try account(snapshot, "codex-work")
        try store.update { $0.setShown(false, for: sub.id); $0.setName("w", for: work.id) }
        let before = store.load()
        let trash = FakeTrash(bin: machine.root + "/Trash")
        let cases: [(FakeSignOutCLI.Behavior, SignOutFailure)] = [
            (.leavesLogin, .loginRemains), (.exits(1), .exitCode(1)), (.timesOut, .timedOut),
        ]

        for (behavior, reason) in cases {
            cli.behavior = behavior
            for target in [sub, work] {
                let result = await removal.remove(target, trasher: trash)
                #expect(result == .signOutFailed(reason))
                #expect(result.failureText == "로그아웃하지 못했어요")
            }
        }

        #expect(cli.signOuts.count == 6)
        #expect(trash.trashed.isEmpty)
        #expect(store.load() == before)
        #expect(FileManager.default.fileExists(atPath: sub.home + "/.credentials.json"))
        #expect(FileManager.default.fileExists(atPath: work.home + "/auth.json"))
        let after = await engine.rediscover().accounts.map(\.name)
        // codex-work keeps the name it was given.
        #expect(after == ["claude", "claude-sub", "codex", "w"])
        #expect(machine.log.text.contains("loginRemains"))
        #expect(machine.log.text.contains("timedOut"))
    }

    @Test func noCLIToSignOutWithChangesNothing() async throws {
        let bare = FakeMachine()
        bare.makeCodexAccount(".codex-work", token: "work")
        _ = FakeSignOutCLI(bare)
        let work = try #require(await UsageEngine(environment: bare.environment).restore().accounts.first)
        let before = SettingsStore(environment: bare.environment).load()
        let trash = FakeTrash()

        let result = await AccountRemoval(environment: bare.environment).remove(work, trasher: trash)

        #expect(result == .signOutFailed(.noCommand))
        #expect(result.failureText == "로그아웃하지 못했어요")
        #expect(bare.processes.runs.isEmpty)
        #expect(trash.trashed.isEmpty)
        #expect(SettingsStore(environment: bare.environment).load() == before)
    }

    @Test func aKeychainThatCannotBeReadAfterTheSignOutChangesNothing() async throws {
        machine.makeKeychainClaudeAccount(".claude-key", token: "key")
        machine.http.reply(to: Claude.usageURL, bearer: "key", body: MultiAccountTests.claudeWeekly(40))
        let key = try account(await UsageEngine(environment: machine.environment).refresh(), "claude-key")
        let item = ClaudeKeychainService.name(home: key.home, homeDirectory: machine.home)
        let keychain = machine.keychain
        machine.processes.handler = { _ in
            keychain.items[item] = .blocked
            return ProcessResult(exitCode: 0, stdout: Data())
        }
        let before = store.load()
        let trash = FakeTrash()

        let result = await removal.remove(key, trasher: trash)

        guard case .signOutFailed(.unconfirmed) = result else {
            Issue.record("a blocked Keychain after the sign-out ended as \(result)")
            return
        }
        #expect(trash.trashed.isEmpty)
        #expect(store.load() == before)
    }

    // MARK: the Trash after the sign-out

    @Test func aTrashThatFailsLeavesTheSettings() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let sub = try account(await engine.refresh(), "claude-sub")
        try store.update { $0.setShown(false, for: sub.id) }
        let before = store.load()
        let trash = FakeTrash(failing: true)

        let result = await removal.remove(sub, trasher: trash)

        #expect(result == .trashFailed)
        #expect(result.failureText == "휴지통으로 옮기지 못했어요")
        #expect(cli.signOuts.count == 1)
        #expect(trash.trashed == [sub.id])
        #expect(store.load() == before)
        #expect(FileManager.default.fileExists(atPath: sub.id))
    }

    // MARK: forgotten, folder kept

    @Test func aLinkedFolderIsForgottenNotSignedOutNotMovedAndRememberedByRealPath() async throws {
        addLinkedCodex()
        let engine = UsageEngine(environment: machine.environment)
        let linked = try account(await engine.refresh(), "codex-linked")
        try store.update { $0.setShown(false, for: linked.id); $0.setName("spare", for: linked.id) }
        let trash = FakeTrash()

        let result = await removal.remove(linked, trasher: trash)

        #expect(result == .removed)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed.isEmpty)
        let settings = store.load()
        #expect(settings.removedFolders == [real(linked.id)])
        #expect(settings.addedFolders.isEmpty)
        #expect(!settings.order.contains(linked.id))
        #expect(settings.accounts[linked.id] == nil)
        #expect(FileManager.default.fileExists(atPath: machine.path("Backups/linked/auth.json")))
        let after = await engine.rediscover()
        #expect(after.accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
        // Another run, another engine: still left out.
        let restarted = await UsageEngine(environment: machine.environment).refresh()
        #expect(restarted.accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
        expectNoAppWriteUnderHome()
    }

    @Test func aCopyIsForgottenWithoutASignOutAndItsFolderKept() async throws {
        machine.makeCodexAccount(".codex-copy", token: "work", refreshToken: "work-refresh")
        let engine = UsageEngine(environment: machine.environment)
        let copy = try account(await engine.refresh(), "codex-copy")
        #expect(copy.isCopy)
        let trash = FakeTrash()

        let result = await removal.remove(copy, trasher: trash)

        #expect(result == .removed)
        #expect(cli.signOuts.isEmpty)
        #expect(trash.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: copy.home + "/auth.json"))
        #expect(store.load().removedFolders == [real(copy.id)])
        #expect(!(await engine.rediscover().accounts.map(\.name)).contains("codex-copy"))
    }

    @Test func aFolderTakenOffStaysOffUnderAnotherNameInTheHome() async throws {
        addLinkedCodex()
        let engine = UsageEngine(environment: machine.environment)
        let linked = try account(await engine.refresh(), "codex-linked")
        _ = await removal.remove(linked, trasher: FakeTrash())
        machine.symlink(".codex-alias", to: machine.path("Backups/linked"))

        let after = await engine.rediscover()

        #expect(after.accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
    }

    @Test func takingOffAnAddedFolderOutsideTheHomeDropsItFromTheAddedList() async throws {
        let outside = try addOutsideCodex()
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        let account = try #require(snapshot.accounts.first { $0.id == outside })

        let result = await removal.remove(account, trasher: FakeTrash())

        #expect(result == .removed)
        #expect(cli.signOuts.isEmpty)
        let settings = store.load()
        #expect(settings.addedFolders.isEmpty)
        #expect(settings.removedFolders.isEmpty)
        #expect(FileManager.default.fileExists(atPath: outside + "/auth.json"))
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
    }

    @Test func aDefaultAccountIsNeverTakenOff() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let trash = FakeTrash()
        let before = store.load()

        #expect(await removal.remove(try account(snapshot, "claude"), trasher: trash) == .notRemovable)
        #expect(await removal.remove(try account(snapshot, "codex"), trasher: trash) == .notRemovable)
        #expect(trash.trashed.isEmpty)
        #expect(cli.signOuts.isEmpty)
        #expect(store.load() == before)
    }

    // MARK: bringing it back

    @Test func pickingAFoundFolderTakenOffBringsItBack() async throws {
        addLinkedCodex()
        let engine = UsageEngine(environment: machine.environment)
        let linked = try account(await engine.refresh(), "codex-linked")
        _ = await removal.remove(linked, trasher: FakeTrash())
        let snapshot = await engine.rediscover()

        let check = await AccountCreation(environment: machine.environment).checkExistingFolder(linked.id, accounts: snapshot.accounts, settings: store.load())
        #expect(check == .accepted(.codex))
        try store.update { removal.bringBack(linked.id, as: .codex, in: &$0) }

        #expect(store.load().removedFolders.isEmpty)
        #expect(store.load().addedFolders.isEmpty)
        let back = await engine.rediscover(reading: linked.id).accounts.map(\.name)
        #expect(back == ["claude", "claude-sub", "codex", "codex-work", "codex-linked"])
    }

    @Test func pickingAnAddedFolderTakenOffAddsItAgain() async throws {
        let outside = try addOutsideCodex()
        let engine = UsageEngine(environment: machine.environment)
        let account = try #require(await engine.refresh().accounts.first { $0.id == outside })
        _ = await removal.remove(account, trasher: FakeTrash())

        try store.update { removal.bringBack(outside, as: .codex, in: &$0) }

        #expect(store.load().addedFolders == [outside])
        #expect(await engine.rediscover(reading: outside).accounts.map(\.id).contains(outside))
    }

    // MARK: a hand-edited list

    @Test func aRemovedListPartlyBrokenKeepsWhatReadsAndWritesTheRestBack() throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(#"{"order": ["/x"], "removedFolders": ["/a", 7, {"k": 1}, "/b"]}"#.utf8).write(to: URL(fileURLWithPath: store.path))

        #expect(store.load().removedFolders == ["/a", "/b"])
        #expect(store.load().order == ["/x"])
        try store.update { $0.setName("n", for: "/x") }

        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.path))) as? [String: Any]
        let list = try #require(saved?["removedFolders"] as? [Any])
        #expect(list.count == 4)
        #expect(list.compactMap { $0 as? String } == ["/a", "/b"])
        #expect(list.contains { ($0 as? NSNumber)?.intValue == 7 })
    }

    @Test func aRemovedListThatIsNotAListIsKeptAsItWas() throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(#"{"removedFolders": "oops", "order": ["/x"]}"#.utf8).write(to: URL(fileURLWithPath: store.path))

        #expect(store.load().removedFolders == [])
        try store.update { $0.setName("n", for: "/x") }

        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.path))) as? [String: Any]
        #expect(saved?["removedFolders"] as? String == "oops")
        #expect(store.load().order == ["/x"])
    }

    @Test func aSettingsFileFromBeforeHasNoRemovedFoldersAndWritesNone() throws {
        try store.update { $0.setName("n", for: "/x") }

        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.path))) as? [String: Any]
        #expect(saved?["removedFolders"] == nil)
        #expect(store.load().removedFolders == [])
    }
}

/// Stands in for the Trash: records each path, and moves it into `bin` when
/// given one, so the folder is gone from where it was.
final class FakeTrash: FolderTrash, @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    let bin: String?
    let failing: Bool

    init(bin: String? = nil, failing: Bool = false) {
        self.bin = bin
        self.failing = failing
    }

    var trashed: [String] { lock.withLock { paths } }

    struct Refused: Error {}

    func trashItem(atPath path: String) throws {
        lock.withLock { paths.append(path) }
        if failing { throw Refused() }
        guard let bin else { return }
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: path, toPath: bin + "/" + (path as NSString).lastPathComponent)
    }
}
