import Foundation
import Testing
@testable import UsageCore

/// "Add Existing Folder…" and "Remove Account": the Provider told
/// from the login, the two refusals, the "Added manually" mark, and a removal that
/// leaves the folder where it is.
@Suite(.timeLimit(.minutes(1))) struct AddedFolderTests {
    let machine = FakeMachine()

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeClaudeAccount(".claude-sub", token: "sub")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "sub", body: MultiAccountTests.claudeWeekly(92))
        machine.http.reply(to: Codex.usageURL, bearer: "cx", body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Codex.usageURL, bearer: "kept", body: Fixture.capturedBody("codex-usage-2.json"))
    }

    var store: SettingsStore { SettingsStore(environment: machine.environment) }
    var creation: AccountCreation { AccountCreation(environment: machine.environment) }

    func check(_ path: String, _ snapshot: Snapshot) async -> ExistingFolderCheck {
        await creation.checkExistingFolder(path, accounts: snapshot.accounts, settings: store.load())
    }

    func requests(bearer token: String) -> Int {
        machine.http.requests.filter { $0.headers["Authorization"] == "Bearer " + token }.count
    }

    /// A Codex login kept outside the home's naming, as a backup would be.
    func makeKeptCodex() -> String {
        machine.makeCodexAccount("Backups/codex-kept", token: "kept")
        return machine.path("Backups/codex-kept")
    }

    func model(_ snapshot: Snapshot) -> SettingsModel {
        SettingsModel(snapshot: snapshot, settings: store.load(), launchAtLogin: true, version: "0.1.0", homeDirectory: machine.home, now: .now)
    }

    // MARK: telling the Provider

    @Test func aFolderWithAnAuthFileIsCodex() async {
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()

        #expect(await check(makeKeptCodex(), snapshot) == .accepted(.codex))
    }

    @Test func aFolderWithAClaudeLoginIsClaude() async {
        let engine = UsageEngine(environment: machine.environment)
        let snapshot = await engine.refresh()
        machine.makeClaudeAccount("Backups/.claude-old")
        machine.makeKeychainClaudeAccount("Backups/kc")

        #expect(await check(machine.path("Backups/.claude-old"), snapshot) == .accepted(.claude))
        #expect(await check(machine.path("Backups/kc"), snapshot) == .accepted(.claude))
    }

    // MARK: refusals

    @Test func aFolderWithoutALoginIsRefused() async {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        machine.makeFolder("Empty")
        machine.makeFolder("Backups/codex-noauth")
        machine.writeJSON(["OPENAI_API_KEY": "sk"], to: machine.path("Backups/codex-noauth/auth.json"))

        #expect(await check(machine.path("Empty"), snapshot) == .refused("로그인 정보가 없는 폴더예요"))
        #expect(await check(machine.path("Backups/codex-noauth"), snapshot) == .refused("로그인 정보가 없는 폴더예요"))
    }

    @Test func aFolderAlreadyListedIsRefusedUnderAnyName() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        machine.symlink("sub-alias", to: machine.path(".claude-sub"))
        let kept = makeKeptCodex()
        try store.update { $0.addFolder(kept) }

        #expect(await check(machine.path(".claude-sub"), snapshot) == .refused("이미 목록에 있는 폴더예요"))
        #expect(await check(machine.path("sub-alias"), snapshot) == .refused("이미 목록에 있는 폴더예요"))
        #expect(await check(kept, snapshot) == .refused("이미 목록에 있는 폴더예요"))
    }

    // MARK: adding

    @Test func anAddedFolderIsAnAccountMarkedAddedByHandAndReadAtOnce() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        let kept = makeKeptCodex()
        let before = machine.http.requestCount

        try store.update { $0.addFolder(kept) }
        let snapshot = await engine.rediscover(reading: kept)

        try #require(snapshot.accounts.map(\.name) == ["claude", "claude-sub", "codex", "codex-kept"])
        #expect(snapshot.accounts[3].provider == .codex)
        #expect(snapshot.accounts[3].badge == "K")
        #expect(snapshot.accounts[3].reading != nil)
        #expect(requests(bearer: "kept") == 1)
        #expect(machine.http.requestCount == before + 1)
        let rows = model(snapshot).accounts
        #expect(rows.map(\.isAdded) == [false, false, false, true])
        #expect(rows[3].addedTag == "직접 추가")
        #expect(rows[3].info.canRemove)
        #expect(!rows[0].info.canRemove)
        #expect(!rows[2].info.canRemove)
    }

    @Test func anAddedFolderNamedWithADotDropsItForItsNameAndJoinsTheEndOfItsGroup() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.makeClaudeAccount("Backups/.claude-old", token: "old")
        machine.http.reply(to: Claude.usageURL, bearer: "old", body: MultiAccountTests.claudeWeekly(50))
        try store.update { $0.addFolder(machine.path("Backups/.claude-old")) }

        let snapshot = await engine.rediscover(reading: machine.path("Backups/.claude-old"))

        try #require(snapshot.accounts.map(\.name) == ["claude", "claude-sub", "claude-old", "codex"])
        #expect(snapshot.accounts[2].badge == "O")
    }

    @Test func anAddedFolderThatLostItsLoginIsNotAnAccountButStaysListed() async throws {
        let kept = makeKeptCodex()
        try store.update { $0.addFolder(kept) }
        try FileManager.default.removeItem(atPath: kept + "/auth.json")

        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(snapshot.accounts.map(\.name) == ["claude", "claude-sub", "codex"])
        #expect(store.load().addedFolders == [kept])
    }

    // MARK: removing

    @Test func removingAnAddedFolderTakesItOffTheListAndLeavesTheFolder() async throws {
        // Outside the home: a folder that never goes to the Trash, so taken
        // off with "Remove Without Signing Out" it is forgotten with its login left.
        let kept = machine.root + "/elsewhere/codex-kept"
        try FileManager.default.createDirectory(atPath: kept, withIntermediateDirectories: true)
        machine.writeJSON(Codex.auth(token: "kept", refreshToken: "kept-refresh", accountID: "kept"), to: kept + "/auth.json")
        try store.update { $0.addFolder(kept) }
        let engine = UsageEngine(environment: machine.environment)
        let account = try #require(await engine.refresh().accounts.first { $0.id == kept })
        try store.update { $0.setName("my backup", for: kept) }

        #expect(AccountRemoval(environment: machine.environment).removeWithoutSignOut(account, trasher: FakeTrash()) == .removed)
        #expect(machine.processes.runs.isEmpty)
        let snapshot = await engine.rediscover()

        #expect(snapshot.accounts.map(\.name) == ["claude", "claude-sub", "codex"])
        #expect(store.load().addedFolders.isEmpty)
        #expect(FileManager.default.fileExists(atPath: kept + "/auth.json"))
        // Forgotten whole: adding it again starts afresh.
        #expect(store.load().accounts[kept] == nil)
    }

    @Test func aSettingsFileFromBeforeHasNoAddedFolders() throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(#"{"order": ["/x"]}"#.utf8).write(to: URL(fileURLWithPath: store.path))

        #expect(store.load().addedFolders == [])
        #expect(store.load().order == ["/x"])
    }

    @Test func addingTheSameFolderTwiceKeepsOneEntry() throws {
        try store.update { $0.addFolder("/a") }
        try store.update { $0.addFolder("/a") }
        try store.update { $0.addFolder("/b") }

        #expect(store.load().addedFolders == ["/a", "/b"])
    }
}
