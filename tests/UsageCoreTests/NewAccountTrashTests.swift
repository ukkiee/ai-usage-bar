import Foundation
import Testing
@testable import UsageCore

/// The new-account flow's end moves only the folder it made, whole, to the
/// Trash, and only once every condition of spec 4.10 정리 규칙 is known to
/// hold; a CLI starts only in the folder and links prepared for it; a group
/// not seen to end keeps its folder held (AC-28·41·42·43).
@Suite(.serialized, .timeLimit(.minutes(1))) struct NewAccountTrashTests {
    let machine = FakeMachine()
    private let observer = ObserveTrash()

    private func fresh(_ provider: Provider = .codex) throws -> (NewAccountFolder, String, NewAccountFolder.Run) {
        let path = machine.path("." + provider.rawValue + "-sample")
        let folder = NewAccountFolder(creation: AccountCreation(environment: machine.environment), maker: observer)
        try folder.createDirectory(atPath: path)
        return (folder, path, try #require(folder.beginRun()))
    }

    private func end(_ folder: NewAccountFolder, _ run: NewAccountFolder.Run, provider: Provider = .codex,
                     accounts: @Sendable () async -> [AccountSnapshot] = { [] }) async -> NewAccountFolder.Step {
        await folder.runEnded(run, CLILogin.Ended(outcome: .cancelled), provider: provider, accounts: accounts)
    }

    // MARK: R20-2 A login file under another case of its name

    @Test(arguments: ["AUTH.JSON", "Auth.Json", "a/.CREDENTIALS.JSON"])
    func aLoginFileUnderAnotherCaseKeepsTheFolder(_ name: String) async throws {
        let (folder, path, run) = try fresh()
        let file = path + "/" + name
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: file))
        _ = await end(folder, run)
        #expect(observer.requests == 0)
        #expect(FileManager.default.fileExists(atPath: file))
    }

    // MARK: R20-3 A folder not told to be the one made gets no link

    @Test(arguments: [false, true])
    func aPressWhoseFolderIsNotConfirmedMakesNoLinkAndStartsNoCLI(asLink: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".codex/config.toml")
        let creation = fixture.creation
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "swapped", accounts: [])
        let sheet = await creation.sheet(provider: .codex, name: "swapped", accounts: [])
        let accepted = form.accept(sheet, for: edit)
        try #require(accepted)
        try #require(sheet.plan?.links.isEmpty == false)
        let swapping = CountingLinks(SwappingMaker(elsewhere: fixture.machine.path("elsewhere"), asLink: asLink))
        let flow = NewAccountFolder(creation: creation, maker: swapping)

        #expect(throws: UnconfirmedFolder.self) {
            _ = try form.startLogin(after: sheet, for: edit, accounts: [], creation: creation, maker: flow)
        }

        #expect(swapping.links == 0)
        #expect(form.sheet.phase == .failed(AddAccountSheet.folderUnknown))
        #expect(form.unclaimed.isEmpty)
        let run = try #require(flow.beginRun())
        _ = await flow.run(run, provider: .codex, method: .browser, cli: CLILogin(environment: fixture.environment), accounts: { [] }, conversation: nil)
        #expect(fixture.terminal.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.machine.path("elsewhere/config.toml")))
    }

    // MARK: R20-4 The list as it is by the move

    /// A secondary Account inside the folder, known only by its Keychain item
    /// (no login file), listed while the Keychain was asked.
    @Test func anAccountListedWhileTheKeychainAnsweredKeepsTheFolder() async throws {
        let (folder, path, run) = try fresh()
        let inner = path + "/secondary"
        try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: false)
        let account = AccountSnapshot(provider: .claude, home: inner, name: "secondary", isDefault: false)
        let asked = Box<Int>()
        _ = await end(folder, run, accounts: {
            let count = (asked.value ?? 0) + 1
            asked.set(count)
            return count == 1 ? [] : [account]
        })
        #expect(observer.requests == 0)
        #expect(FileManager.default.fileExists(atPath: inner))
    }

    /// A list that keeps changing never settles: the folder is kept.
    @Test func aListThatKeepsChangingKeepsTheFolder() async throws {
        let (folder, _, run) = try fresh()
        let asked = Box<Int>()
        let machine = machine
        _ = await end(folder, run, accounts: {
            let count = (asked.value ?? 0) + 1
            asked.set(count)
            return [AccountSnapshot(provider: .codex, home: machine.path(".codex-other\(count)"), name: "other", isDefault: false)]
        })
        #expect(observer.requests == 0)
    }

    // MARK: R20-5 A link in the home that cannot be told apart

    @Test func aHomeLinkThatCannotBeLookedUpKeepsTheFolder() async throws {
        let (folder, _, run) = try fresh(.claude)
        let manager = FileManager.default
        let locked = machine.path("locked")
        try manager.createDirectory(atPath: locked + "/inside", withIntermediateDirectories: true)
        machine.symlink(".claude-unknown", to: locked + "/inside")
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }
        var info = stat()
        try #require(stat(machine.path(".claude-unknown"), &info) != 0 && errno == EACCES)
        _ = await end(folder, run, provider: .claude)
        #expect(observer.requests == 0)
    }

    /// A link in the home to nowhere is another folder: it keeps nothing.
    @Test func aHomeLinkToNowhereIsAnotherFolder() async throws {
        let (folder, _, run) = try fresh(.claude)
        machine.symlink(".claude-gone", to: machine.path("nowhere"))
        _ = await end(folder, run, provider: .claude)
        #expect(observer.requests == 1)
    }

    // MARK: R20-11 Gone while the list was asked

    @Test func noKeychainLookupWhenTheFolderWentWhileTheListWasAsked() async throws {
        let (folder, path, run) = try fresh(.claude)
        let moved = machine.path("moved")
        _ = await end(folder, run, provider: .claude, accounts: {
            try? FileManager.default.moveItem(atPath: path, toPath: moved)
            return []
        })
        #expect(machine.keychain.servicesRead.isEmpty)
        #expect(observer.requests == 0)
    }

    // MARK: R20-6 The links this try prepared

    @Test(arguments: [false, true])
    func aPreparedLinkGoneOrPointedElsewhereStartsNoCLI(repointed: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".codex/config.toml")
        let tried = try await fixture.press(.codex, "relinked")
        let link = tried.path + "/config.toml"
        try #require(fixture.machine.files.symbolicLinkDestination(atPath: link) != nil)
        try FileManager.default.removeItem(atPath: link)
        if repointed { try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: fixture.machine.path("elsewhere")) }

        let outcome = await fixture.runToEnd(tried, .codex)

        #expect(outcome == .failed(AddAccountSheet.planChanged))
        #expect(fixture.terminal.requests.isEmpty)
    }

    /// The links as prepared: the CLI starts.
    @Test func thePreparedLinksStartTheCLI() async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".codex/config.toml")
        let tried = try await fixture.press(.codex, "linked-ok")
        fixture.terminal.exitCode = 1
        _ = await fixture.runToEnd(tried, .codex)
        #expect(fixture.terminal.requests.count == 1)
    }

    // MARK: R20-9 An existing folder without a login, under a fixed alias

    @Test func aStableAliasToAnEmptyFolderIsUsedAsItIs() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let machine = fixture.machine
        machine.makeFolder("empty-folder")
        machine.symlink(".codex-stable", to: machine.path("empty-folder"))
        let creation = fixture.creation
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "stable", accounts: [])
        let checked = await creation.sheet(provider: .codex, name: "stable", accounts: [])
        let accepted = form.accept(checked, for: edit)
        try #require(accepted && checked.canLogIn)
        let press = try #require(form.submission)
        let fresh = await creation.sheet(provider: .codex, name: "stable", accounts: [])
        let plan = try #require(fresh.plan)
        try #require(!plan.createsFolder && plan.links.isEmpty)
        let folder = NewAccountFolder(creation: creation, maker: fixture.maker)
        let answer = try form.startLogin(after: fresh, for: press, accounts: [], creation: creation, maker: folder)
        #expect(answer == plan)
        #expect(folder.madeFolder == nil)

        // Used, never owned: the CLI starts there, and its failure moves nothing.
        fixture.terminal.exitCode = 1
        let run = try #require(folder.beginRun())
        _ = await folder.run(run, provider: .codex, method: .browser, cli: CLILogin(environment: fixture.environment), accounts: { [] }, conversation: nil)
        #expect(fixture.terminal.requests.count == 1)
        #expect(fixture.maker.trashed.isEmpty)
        #expect(machine.files.isDirectory(atPath: machine.path("empty-folder")))
    }

    // MARK: R20-10 A group not seen to end keeps its folder held

    @Test func aGroupNotSeenToEndHoldsItsFolderUntilItIs() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let machine = fixture.machine
        machine.makeFolder(".codex-held")
        let home = machine.path(".codex-held")
        let terminal = fixture.terminal
        terminal.exitCode = 1
        terminal.groupEnds = false
        let cli = CLILogin(environment: fixture.environment)
        _ = await cli.run(.codex, home: home)
        try #require(terminal.requests.count == 1)

        // The next login in the folder waits, and the Account is not removed.
        terminal.groupEnds = true
        let next = Task { await cli.run(.codex, home: home) }
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(terminal.requests.count == 1)
        let account = AccountSnapshot(provider: .codex, home: home, name: "codex-held", isDefault: false)
        let removal = AccountRemoval(environment: fixture.environment)
        let trash = FakeTrash()
        FakeSignOutCLI(machine).install([.codex])
        #expect(!removal.mayRemove(account, loginFolder: nil))
        #expect(await removal.remove(account, trasher: trash) == .loggingIn)
        #expect(trash.trashed.isEmpty)

        // Seen to end: the next login starts, and once it is done the Account goes.
        terminal.sessions[0].groupEndsLater()
        try await machine.waitUntil("the next CLI") { terminal.requests.count == 2 }
        _ = await next.value
        try await machine.waitUntil("the folder let go") { !FolderLogins.shared.whileHeld { $0.contains(home) } }
        #expect(await removal.remove(account, trasher: trash) == .removed)
        #expect(trash.trashed == [home])
    }
}

/// Counts the links asked of a maker.
private final class CountingLinks: AccountFolderMaker, @unchecked Sendable {
    private let base: any AccountFolderMaker
    private let lock = NSLock()
    private var count = 0
    var links: Int { lock.withLock { count } }
    init(_ base: any AccountFolderMaker) { self.base = base }
    func createDirectory(atPath path: String) throws { try base.createDirectory(atPath: path) }
    func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
        lock.withLock { count += 1 }
        try base.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }
}
