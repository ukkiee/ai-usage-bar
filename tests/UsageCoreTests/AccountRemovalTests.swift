import Foundation
import Testing
@testable import UsageCore

/// "계정 제거" (spec 4.15 removal line, AC-42): which Accounts may be taken
/// off, which folders may go to the Trash, what the settings hold after a
/// removal, the next discovery skipping it, the Trash double, and bringing a
/// folder back with "기존 폴더 추가…". Nothing here touches the real Trash.
@Suite(.timeLimit(.minutes(1))) struct AccountRemovalTests {
    let machine = FakeMachine()

    init() {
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

    /// No Keychain write, no login file written, no process run (`security`).
    func expectNoCredentialWrite(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(machine.processes.runs.isEmpty, sourceLocation: sourceLocation)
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

    @Test func theConfirmationNamesTheAccountAndForAClaudeAccountTheKeychain() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let sub = removal.confirmation(for: try account(snapshot, "claude-sub"))
        let work = removal.confirmation(for: try account(snapshot, "codex-work"))

        #expect(sub.title == "claude-sub 계정 제거")
        #expect(sub.keychainNote == "Claude 로그인 정보는 키체인에 남아요.")
        #expect(sub.trashLock == nil)
        #expect(work.title == "codex-work 계정 제거")
        #expect(work.keychainNote == nil)
        #expect(RemovalConfirmation.trashTitle == "폴더도 휴지통으로 옮기기")
        #expect(RemovalConfirmation.cancelTitle == "취소")
        #expect(RemovalConfirmation.removeTitle == "제거")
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
        expectNoCredentialWrite()
    }

    // MARK: taking off, folder kept

    @Test func takingOffAFoundAccountRemembersItsRealPathAndForgetsItsOrderAndHiding() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        let sub = try account(snapshot, "claude-sub")
        try store.update { $0.setShown(false, for: sub.id); $0.setName("spare", for: sub.id) }
        let trash = FakeTrash()

        let result = removal.remove(sub, trash: false, trasher: trash)

        #expect(result == .removed)
        let settings = store.load()
        #expect(settings.removedFolders == [real(sub.id)])
        #expect(settings.addedFolders.isEmpty)
        #expect(!settings.order.contains(sub.id))
        #expect(settings.accounts[sub.id] == nil)
        #expect(trash.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: sub.id + "/.credentials.json"))
        let after = await engine.rediscover()
        #expect(after.accounts.map(\.name) == ["claude", "codex", "codex-work"])
        // Another run, another engine: still left out.
        let restarted = await UsageEngine(environment: machine.environment).refresh()
        #expect(restarted.accounts.map(\.name) == ["claude", "codex", "codex-work"])
        expectNoCredentialWrite()
    }

    @Test func aFolderTakenOffStaysOffUnderAnotherNameInTheHome() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let sub = try account(await engine.refresh(), "claude-sub")
        _ = removal.remove(sub, trash: false, trasher: FakeTrash())
        machine.symlink(".claude-alias", to: sub.id)

        let after = await engine.rediscover()

        #expect(after.accounts.map(\.name) == ["claude", "codex", "codex-work"])
    }

    @Test func takingOffAnAddedFolderDropsItFromTheAddedList() async throws {
        let kept = try addKeptCodex()
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        try store.update { $0.setName("my backup", for: kept) }

        let result = removal.remove(try account(snapshot, "codex-kept"), trash: false, trasher: FakeTrash())

        #expect(result == .removed)
        let settings = store.load()
        #expect(settings.addedFolders.isEmpty)
        #expect(settings.removedFolders.isEmpty)
        #expect(settings.accounts[kept] == nil)
        #expect(!settings.order.contains(kept))
        #expect(FileManager.default.fileExists(atPath: kept + "/auth.json"))
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
        expectNoCredentialWrite()
    }

    // MARK: taking off, folder to the Trash

    @Test func takingOffWithTheTrashMovesTheFolderOnceThenForgetsIt() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let work = try account(await engine.refresh(), "codex-work")
        let trash = FakeTrash(bin: machine.root + "/Trash")

        let result = removal.remove(work, trash: true, trasher: trash)

        #expect(result == .removed)
        #expect(trash.trashed == [work.id])
        #expect(!FileManager.default.fileExists(atPath: work.id))
        #expect(FileManager.default.fileExists(atPath: machine.root + "/Trash/.codex-work/auth.json"))
        let settings = store.load()
        // Gone from disk, so nothing to skip: a new folder of that name is found.
        #expect(settings.removedFolders.isEmpty)
        #expect(!settings.order.contains(work.id))
        #expect(settings.accounts[work.id] == nil)
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "claude-sub", "codex"])
        expectNoCredentialWrite()
    }

    @Test func aTrashThatFailsLeavesTheAccountAndTheSettings() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let sub = try account(await engine.refresh(), "claude-sub")
        try store.update { $0.setShown(false, for: sub.id) }
        let before = store.load()
        let trash = FakeTrash(failing: true)

        let result = removal.remove(sub, trash: true, trasher: trash)

        #expect(result == .failed("휴지통으로 옮기지 못했어요"))
        #expect(trash.trashed == [sub.id])
        #expect(store.load() == before)
        #expect(FileManager.default.fileExists(atPath: sub.id + "/.credentials.json"))
        #expect(await engine.rediscover().accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
        expectNoCredentialWrite()
    }

    @Test func aLinkedFolderAskedToGoToTheTrashIsNeitherMovedNorForgotten() async throws {
        machine.makeCodexAccount("Backups/linked", token: "kept")
        machine.symlink(".codex-linked", to: machine.path("Backups/linked"))
        let engine = UsageEngine(environment: machine.environment)
        let linked = try account(await engine.refresh(), "codex-linked")
        let before = store.load()
        let trash = FakeTrash()

        let result = removal.remove(linked, trash: true, trasher: trash)

        #expect(result == .failed("휴지통으로 옮기지 못했어요"))
        #expect(trash.trashed.isEmpty)
        #expect(store.load() == before)
    }

    @Test func aDefaultAccountIsNeverTakenOff() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let trash = FakeTrash()
        let before = store.load()

        #expect(removal.remove(try account(snapshot, "claude"), trash: true, trasher: trash) != .removed)
        #expect(removal.remove(try account(snapshot, "codex"), trash: false, trasher: trash) != .removed)
        #expect(trash.trashed.isEmpty)
        #expect(store.load() == before)
    }

    // MARK: bringing it back

    @Test func pickingAFoundFolderTakenOffBringsItBack() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let sub = try account(await engine.refresh(), "claude-sub")
        _ = removal.remove(sub, trash: false, trasher: FakeTrash())
        let snapshot = await engine.rediscover()

        let check = await AccountCreation(environment: machine.environment).checkExistingFolder(sub.id, accounts: snapshot.accounts, settings: store.load())
        #expect(check == .accepted(.claude))
        try store.update { removal.bringBack(sub.id, as: .claude, in: &$0) }

        #expect(store.load().removedFolders.isEmpty)
        #expect(store.load().addedFolders.isEmpty)
        #expect(await engine.rediscover(reading: sub.id).accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work"])
    }

    @Test func pickingAnAddedFolderTakenOffAddsItAgain() async throws {
        let kept = try addKeptCodex()
        let engine = UsageEngine(environment: machine.environment)
        _ = removal.remove(try account(await engine.refresh(), "codex-kept"), trash: false, trasher: FakeTrash())

        try store.update { removal.bringBack(kept, as: .codex, in: &$0) }

        #expect(store.load().addedFolders == [kept])
        #expect(await engine.rediscover(reading: kept).accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-work", "codex-kept"])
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
