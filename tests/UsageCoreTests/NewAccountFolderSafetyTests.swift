import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// Counts the moves to the Trash the flow asks for and carries none out.
final class ObserveTrash: AccountFolderMaker, @unchecked Sendable {
    private let base = LocalAccountFolderMaker()
    private let lock = NSLock()
    private var attempts = 0
    var requests: Int { lock.withLock { attempts } }
    func createDirectory(atPath path: String) throws { try base.createDirectory(atPath: path) }
    func createSymbolicLink(atPath path: String, withDestinationPath dest: String) throws {
        try base.createSymbolicLink(atPath: path, withDestinationPath: dest)
    }
    func trashFolder(atPath path: String) throws {
        lock.withLock { attempts += 1 }
        throw CocoaError(.fileWriteNoPermission)
    }
}

/// Makes the folder, then puts something else at its path before the flow
/// opens it: another folder holding a file, or a link to one.
struct SwappingMaker: AccountFolderMaker {
    let elsewhere: String
    let asLink: Bool
    func createDirectory(atPath path: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(atPath: path, withIntermediateDirectories: false)
        try manager.moveItem(atPath: path, toPath: path + "-moved")
        try manager.createDirectory(atPath: elsewhere, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: URL(fileURLWithPath: elsewhere + "/keep.txt"))
        if asLink {
            try manager.createSymbolicLink(atPath: path, withDestinationPath: elsewhere)
        } else {
            try manager.moveItem(atPath: elsewhere, toPath: path)
        }
    }
    func createSymbolicLink(atPath path: String, withDestinationPath dest: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: dest)
    }
}

/// The new-account folder goes to the Trash only when it is what the flow
/// made, and the flow's runs end once (spec 4.10, AC-28·43).
@Suite(.serialized, .timeLimit(.minutes(1))) struct NewAccountFolderSafetyTests {
    let machine = FakeMachine()
    private let observer = ObserveTrash()

    private func fresh(_ provider: Provider = .codex) throws -> (NewAccountFolder, String, NewAccountFolder.Run) {
        let path = machine.path("." + provider.rawValue + "-sample")
        let folder = NewAccountFolder(creation: AccountCreation(environment: machine.environment), maker: observer)
        try folder.createDirectory(atPath: path)
        return (folder, path, try #require(folder.beginRun()))
    }

    private func end(_ folder: NewAccountFolder, _ run: NewAccountFolder.Run, _ outcome: CLILoginOutcome, provider: Provider = .codex,
                     groupEnded: Bool = true, accounts: @Sendable () async -> [AccountSnapshot] = { [] }) async -> NewAccountFolder.Step {
        await folder.runEnded(run, CLILogin.Ended(outcome: outcome, groupEnded: groupEnded), provider: provider, accounts: accounts)
    }

    // MARK: The flow's end

    @Test func successClosesTheFlowToSwitches() async throws {
        let (folder, _, run) = try fresh()
        #expect(await end(folder, run, .loggedIn) == .loggedIn)
        #expect(observer.requests == 0)
        #expect(folder.beginRun() == nil)
    }

    /// A switch pressed as the login landed: the run it replaced exited 0 and
    /// was cancelled with the login already in the folder. The login is told
    /// once, and the switch's run starts no CLI.
    @Test func aSwitchAtTheLastMomentStillTellsTheLoginOnce() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.codex, "late-switch")
        let first = tried.beginRun()
        let second = try #require(tried.switchRun())
        fixture.machine.makeCodexAccount(".codex-late-switch")

        let firstStep = await tried.ended(first, .cancelled, exitStatus: 0, accounts: { [] })
        let secondStep = await tried.run(second, cli: CLILogin(environment: fixture.environment), method: .deviceCode, accounts: { [] })

        #expect(firstStep == .loggedIn)
        #expect(secondStep == .continues)
        #expect(fixture.terminal.requests.isEmpty)
        #expect(!tried.beginsAnotherRun())
        #expect(tried.trashed.isEmpty)
    }

    /// R20-8: a replaced run that never ran its CLI, or was cancelled before
    /// its CLI exited 0, is no login, whatever its folder holds by then.
    @Test(arguments: [nil, 1] as [Int32?])
    func aReplacedRunWithoutAnExit0IsNoLogin(exitStatus: Int32?) async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.codex, "never-ran")
        let first = tried.beginRun()
        let second = try #require(tried.switchRun())
        fixture.machine.makeCodexAccount(".codex-never-ran")

        let firstStep = await tried.ended(first, .cancelled, exitStatus: exitStatus, accounts: { [] })
        let secondStep = await tried.run(second, cli: CLILogin(environment: fixture.environment), method: .deviceCode, accounts: { [] })

        #expect(firstStep == .continues)
        #expect(secondStep == .ended(.failed(AddAccountSheet.alreadyLoggedIn), trashed: false))
        #expect(fixture.terminal.requests.isEmpty)
        #expect(tried.trashed.isEmpty)
    }

    /// The login of the run a switch replaced, told after the switch's run
    /// ended without one: the flow's end is the login, once.
    @Test func aLoginAfterTheSwitchsRunEndedIsStillTold() async throws {
        let (folder, _, first) = try fresh()
        let second = try #require(folder.beginRun())
        #expect(await end(folder, second, .failed(AddAccountSheet.alreadyLoggedIn)) == .continues)
        #expect(await end(folder, first, .loggedIn) == .loggedIn)
        #expect(observer.requests == 0)
        #expect(folder.beginRun() == nil)
    }

    @Test func aTrashErrorLeavesTheFolderAndEndsTheFlow() async throws {
        let (folder, path, run) = try fresh()
        let step = await end(folder, run, .failed("test"))
        #expect(step == .ended(.failed("test"), trashed: false))
        #expect(observer.requests == 1)
        #expect(machine.files.isDirectory(atPath: path))
        #expect(folder.beginRun() == nil)
    }

    // MARK: What keeps the folder

    @Test(arguments: [false, true])
    func twoSpellingsOfOneFolderProtectIt(listed: Bool) async throws {
        let (folder, path, run) = try fresh()
        let spelling = machine.path(".codex-SAMPLE")
        let identities = LocalAccountFolderMaker()
        let actual = try #require(identities.folderIdentity(atPath: path))
        try #require(identities.folderIdentity(atPath: spelling) == actual)
        let real = machine.files.resolvingSymlinks(inPath: spelling)
        let account = AccountSnapshot(provider: .codex, home: spelling, name: "sample", isDefault: false)
        if !listed { try #require(await FolderLogins.shared.enter(spelling, real: real)) }
        defer { if !listed { FolderLogins.shared.leave(spelling) } }
        _ = await end(folder, run, .cancelled, accounts: { listed ? [account] : [] })
        #expect(observer.requests == 0)
    }

    @Test func keychainLoginPresentByTheTimeTheListReturns() async throws {
        let (folder, path, run) = try fresh(.claude)
        let service = ClaudeKeychainService.name(home: path, homeDirectory: machine.home)
        let machine = machine
        _ = await end(folder, run, .cancelled, provider: .claude, accounts: {
            machine.keychain.items[service] = .found("{}")
            return []
        })
        #expect(machine.keychain.items[service] == .found("{}"))
        #expect(observer.requests == 0)
    }

    @Test func keychainLoginUnderAnAlias() async throws {
        let (folder, path, run) = try fresh(.claude)
        let alias = machine.path(".claude-secondary")
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: path)
        let service = ClaudeKeychainService.name(home: alias, homeDirectory: machine.home)
        machine.keychainCredential(Claude.oauth(), service: service)
        try #require(await ClaudeCredentialStore(environment: machine.environment).read(home: alias) != nil)
        _ = await end(folder, run, .cancelled, provider: .claude)
        #expect(observer.requests == 0)
    }

    @Test func cannotEstablishIdentityOfAListedAlias() async throws {
        let (folder, path, run) = try fresh()
        let manager = FileManager.default
        let parent = machine.path("bookmarks")
        let alias = parent + "/account"
        try manager.createDirectory(atPath: parent, withIntermediateDirectories: false)
        try manager.createSymbolicLink(atPath: alias, withDestinationPath: path)
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent) }
        try #require(machine.files.presence(atPath: alias) == .unknown)
        let account = AccountSnapshot(provider: .codex, home: alias, name: "listed", isDefault: false)
        _ = await end(folder, run, .cancelled, accounts: { [account] })
        #expect(observer.requests == 0)
    }

    @Test func anAccountBelowTheCandidateSurvives() async throws {
        let (folder, path, run) = try fresh()
        let nested = path + "/secondary"
        machine.makeClaudeAccount(".codex-sample/secondary")
        _ = try SettingsStore(environment: machine.environment).update { $0.addFolder(nested) }
        let found = await AccountDiscovery(environment: machine.environment).discover()
        let known = try #require(found.first { $0.home == nested && $0.provider == .claude })
        let account = AccountIdentity.snapshot(for: known, settings: nil)
        _ = await end(folder, run, .cancelled, accounts: { [account] })
        #expect(observer.requests == 0)
    }

    /// Only a login file deep inside: the look goes to every depth.
    @Test func aLoginFileDeepInsideKeepsTheFolder() async throws {
        let (folder, path, run) = try fresh()
        try FileManager.default.createDirectory(atPath: path + "/a/b", withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: path + "/a/b/auth.json"))
        _ = await end(folder, run, .cancelled)
        #expect(observer.requests == 0)
    }

    @Test func noKeychainLookupAfterTheFolderIsGone() async throws {
        let (folder, path, run) = try fresh(.claude)
        try FileManager.default.moveItem(atPath: path, toPath: machine.path("moved"))
        _ = await end(folder, run, .cancelled, provider: .claude)
        #expect(observer.requests == 0)
        #expect(machine.keychain.servicesRead.isEmpty)
    }

    @Test func makingADirectoryRefusesAnExistingEmptyDirectory() async throws {
        let (_, path, _) = try fresh()
        let maker = LocalAccountFolderMaker()
        #expect(throws: (any Error).self) { try maker.createDirectory(atPath: path) }
    }

    // MARK: Through the app's runs

    @Test func aNormalRetryRecreatesTheLinksAfterCleanup() async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".codex/config.toml")
        let first = try await fixture.press(.codex, "retry")
        fixture.terminal.exitCode = 1
        _ = await fixture.runToEnd(first, .codex)
        try #require(!fixture.exists(first.path))
        let second = try await fixture.press(.codex, "retry")
        #expect(second.path == first.path)
        #expect(fixture.machine.files.symbolicLinkDestination(atPath: second.path + "/config.toml") == fixture.machine.path(".codex/config.toml"))
    }

    /// The X's flow moves away the folder a new try of the same name prepared
    /// before the X's look: the new try's CLI does not start without it.
    @Test func nextAttemptHasItsFolderWhenThePreviousXFinishes() async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".codex/config.toml")
        let first = try await fixture.press(.codex, "overlap")
        let firstRun = first.beginRun()
        let planned = try await fixture.creation.plan(provider: .codex, name: "overlap", accounts: []).get()
        try #require(!planned.createsFolder)
        let second = try TriedFolder.make(planned, creation: fixture.creation, maker: fixture.maker)
        let next = second.beginRun()
        _ = await first.ended(firstRun, .cancelled, accounts: { [] })
        fixture.terminal.exitCode = 1
        let existed = Box<Bool>()
        let files = fixture.machine.files
        fixture.terminal.login = { _ in existed.set(files.isDirectory(atPath: planned.folder)) }
        _ = await NewAccountFolderCleanupTests.runToEnd(CLILogin(environment: fixture.environment), second, next, .codex)
        #expect(fixture.terminal.requests.isEmpty || existed.value == true)
    }

    /// A press of the same name waits for the flow before it to end, so it
    /// plans after that flow's folder was judged.
    @Test func aPressWaitsForTheEarlierFlowOfItsFolder() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let first = try await fixture.press(.codex, "waits")
        let run = first.beginRun()
        let waited = Box<Bool>()
        let path = first.path
        let press = Task {
            await NewAccountFolder.waitForEarlierFlows(at: path)
            waited.set(true)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(waited.value == nil)
        _ = await first.ended(run, .cancelled, accounts: { [] })
        await press.value
        #expect(waited.value == true)
        #expect(!fixture.exists(path))
    }

    @Test func retryAfterLinkFailureStillOwnsTheFolderOnCancel() async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".codex/config.toml")
        var form = try await Self.formAfterLinkFailure(fixture, name: "link-error")
        let creation = fixture.creation
        let retry = form.edit(provider: .codex, name: "link-error", accounts: [])
        let again = await creation.sheet(provider: .codex, name: "link-error", accounts: [])
        let retryAccepted = form.accept(again, for: retry)
        try #require(retryAccepted)
        let second = NewAccountFolder(creation: creation, maker: fixture.maker)
        let plan = try #require(try form.startLogin(after: again, for: retry, accounts: [], creation: creation, maker: second))
        try #require(!plan.createsFolder)
        #expect(form.unclaimed.isEmpty)
        let run = try #require(second.beginRun())
        _ = await second.runEnded(run, CLILogin.Ended(outcome: .cancelled), provider: .codex, accounts: { [] })
        #expect(!fixture.exists(plan.folder))
        #expect(fixture.maker.trashed == [plan.folder])
    }

    /// Leaving the name screen right after the link failure.
    @Test func leavingAfterLinkFailureTrashesTheFolder() async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".codex/config.toml")
        let form = try await Self.formAfterLinkFailure(fixture, name: "link-leave")
        let owned = try #require(form.unclaimed.first)
        let trashed = await NewAccountFolder.endWithoutLogin(owned, creation: fixture.creation, maker: fixture.maker, accounts: { [] })
        #expect(trashed)
        #expect(!fixture.exists(owned.path))
        #expect(fixture.maker.trashed == [owned.path])
    }

    /// R20-7: a second name's link failure in the same form keeps the first
    /// name's folder too, so leaving judges both.
    @Test func twoNamesLinkFailuresAreBothJudgedOnLeaving() async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeShared(".codex/config.toml")
        var form = try await Self.formAfterLinkFailure(fixture, name: "first-name")
        try await Self.failLinks(&form, fixture, name: "second-name")
        let owned = form.unclaimed.map(\.path)
        #expect(owned == [fixture.machine.path(".codex-first-name"), fixture.machine.path(".codex-second-name")])
        for folder in form.unclaimed {
            _ = await NewAccountFolder.endWithoutLogin(folder, creation: fixture.creation, maker: fixture.maker, accounts: { [] })
        }
        #expect(fixture.maker.trashed == owned)
    }

    /// R20-7: while a press waits for the try before of its folder, "계속"
    /// and Return are off and the wait shows; the wait over, they are back.
    @Test func aPressWaitingForTheTryBeforeTurnsContinueOff() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let creation = fixture.creation
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: "waiting", accounts: [])
        let accepted = form.accept(await creation.sheet(provider: .codex, name: "waiting", accounts: []), for: edit)
        try #require(accepted)
        let press = try #require(form.submission)
        form.waitForEarlierFlow(press)
        #expect(form.sheet.waitsForEarlierFlow)
        #expect(form.submission == nil)
        #expect(form.loginPlan == nil)
        form.endWait()
        #expect(!form.sheet.waitsForEarlierFlow)
        #expect(form.submission == press)
    }

    private static func failLinks(_ form: inout NewAccountForm, _ fixture: NewAccountFolderCleanupTests, name: String) async throws {
        struct FailingLink: AccountFolderMaker {
            let base = LocalAccountFolderMaker()
            func createDirectory(atPath path: String) throws { try base.createDirectory(atPath: path) }
            func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        let creation = fixture.creation
        let edit = form.edit(provider: .codex, name: name, accounts: [])
        let sheet = await creation.sheet(provider: .codex, name: name, accounts: [])
        let accepted = form.accept(sheet, for: edit)
        try #require(accepted)
        let flow = NewAccountFolder(creation: creation, maker: FailingLink())
        #expect(throws: (any Error).self) {
            _ = try form.startLogin(after: sheet, for: edit, accounts: [], creation: creation, maker: flow)
        }
    }

    private static func formAfterLinkFailure(_ fixture: NewAccountFolderCleanupTests, name: String) async throws -> NewAccountForm {
        struct FailingLink: AccountFolderMaker {
            let base = LocalAccountFolderMaker()
            func createDirectory(atPath path: String) throws { try base.createDirectory(atPath: path) }
            func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        let creation = fixture.creation
        var form = NewAccountForm(provider: .codex)
        let edit = form.edit(provider: .codex, name: name, accounts: [])
        let sheet = await creation.sheet(provider: .codex, name: name, accounts: [])
        let accepted = form.accept(sheet, for: edit)
        try #require(accepted)
        let first = NewAccountFolder(creation: creation, maker: FailingLink())
        #expect(throws: (any Error).self) {
            _ = try form.startLogin(after: sheet, for: edit, accounts: [], creation: creation, maker: first)
        }
        try #require(form.sheet.phase == .failed(AddAccountSheet.folderFailed))
        try #require(!form.unclaimed.isEmpty)
        return form
    }

    // MARK: Replaced paths

    /// What is at the path right after making is not taken as made: making
    /// stops there, nothing of it goes, and no CLI starts there.
    @Test(arguments: [false, true])
    func somethingElsePutAtThePathRightAfterMaking(asLink: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        let elsewhere = fixture.machine.path("elsewhere")
        let path = fixture.machine.path(".codex-swapped")
        let folder = NewAccountFolder(creation: fixture.creation, maker: SwappingMaker(elsewhere: elsewhere, asLink: asLink))
        #expect(throws: UnconfirmedFolder.self) { try folder.createDirectory(atPath: path) }
        let run = try #require(folder.beginRun())

        let step = await folder.run(run, provider: .codex, method: .browser, cli: CLILogin(environment: fixture.environment),
                                    accounts: { [] }, conversation: nil)

        #expect(folder.madeFolder == nil)
        #expect(fixture.terminal.requests.isEmpty)
        #expect(step == .ended(.failed(AddAccountSheet.folderUnknown), trashed: false))
        let kept = asLink ? elsewhere : path
        #expect(try String(contentsOfFile: kept + "/keep.txt", encoding: .utf8) == "keep")
    }

    /// The folder replaced after the last look, just before the move (the
    /// gap spec 11 accepts): the folder then at the path goes to the Trash
    /// whole, with what it holds, so it can be put back. Nothing is deleted.
    @Test func aFolderPutAtThePathAfterTheLookGoesWholeToTheTrash() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.codex, "after-look")
        fixture.terminal.exitCode = 1
        let path = tried.path
        let moved = fixture.machine.path("moved-away")
        tried.beforeTrash { _ in
            try! FileManager.default.moveItem(atPath: path, toPath: moved)
            try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
            try! Data("keep".utf8).write(to: URL(fileURLWithPath: path + "/keep.txt"))
        }

        _ = await fixture.runToEnd(tried, .codex)

        #expect(tried.trashed == [path])
        let place = try #require(tried.trashedTo.first)
        #expect(try String(contentsOfFile: place + "/keep.txt", encoding: .utf8) == "keep")
        #expect(fixture.exists(moved))
    }

    /// A login file written after the last look, just before the move: it
    /// goes to the Trash with the folder, whole, and is not deleted.
    @Test func aLoginWrittenAfterTheLookGoesWholeToTheTrash() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.codex, "late-login")
        fixture.terminal.exitCode = 1
        let path = tried.path
        tried.beforeTrash { _ in try! Data("{}".utf8).write(to: URL(fileURLWithPath: path + "/auth.json")) }

        _ = await fixture.runToEnd(tried, .codex)

        #expect(tried.trashed == [path])
        let place = try #require(tried.trashedTo.first)
        #expect(fixture.exists(place + "/auth.json"))
    }

    // MARK: The CLI's group

    @Test(arguments: [false, true])
    func theFolderGoesOnlyOnceTheGroupIsKnownGone(groupEnds: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.codex, "group")
        fixture.terminal.exitCode = 1
        fixture.terminal.groupEnds = groupEnds

        _ = await fixture.runToEnd(tried, .codex)

        #expect(fixture.exists(tried.path) == !groupEnds)
        #expect(tried.trashed.count == (groupEnds ? 1 : 0))
    }
}
