import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// An existing folder reached through a link may be logged in under its real
/// path's Keychain name: no new CLI starts in it.
@Suite(.serialized, .timeLimit(.minutes(1))) struct AliasKeychainTests {
    /// The folder's real path, as Foundation spells it.
    static func realName(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    @Test(arguments: [true, false])
    func thePlanRefusesAnAliasLoggedInUnderItsRealName(loggedIn: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder("real-claude")
        fixture.machine.link(".claude-alias", to: fixture.machine.home + "/real-claude")
        if loggedIn {
            let service = ClaudeKeychainService.name(home: Self.realName(fixture.machine.home + "/real-claude"), homeDirectory: fixture.machine.home)
            fixture.machine.keychain.items[service] = .found("{}")
        }
        let plan = await fixture.creation.plan(provider: .claude, name: "alias", accounts: [])
        if loggedIn {
            #expect(plan == .failure(AccountCreation.Refusal(message: AddAccountSheet.alreadyLoggedIn)))
        } else {
            #expect((try? plan.get())?.createsFolder == false)
        }
    }

    @Test(arguments: [true, false])
    func noCLIStartsInAnAliasLoggedInUnderItsRealName(loggedIn: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder("real-claude")
        fixture.machine.link(".claude-alias", to: fixture.machine.home + "/real-claude")
        let tried = try await fixture.press(.claude, "alias")
        if loggedIn {
            // Logged in under the real name after the plan, before the start.
            let service = ClaudeKeychainService.name(home: Self.realName(fixture.machine.home + "/real-claude"), homeDirectory: fixture.machine.home)
            fixture.machine.keychain.items[service] = .found("{}")
        }
        fixture.terminal.exitCode = 1
        _ = await tried.run(tried.beginRun(), cli: CLILogin(environment: fixture.environment), accounts: { [] })
        #expect(fixture.terminal.requests.count == (loggedIn ? 0 : 1))
    }
}

/// The flow's end asks the Keychain name by name, and a folder gone meanwhile
/// is asked about no more.
@Suite(.serialized, .timeLimit(.minutes(1))) struct KeychainNamesRecheckTests {
    /// Moves the folder away as the first name is answered.
    final class MovingKeychain: KeychainReader, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        let move: @Sendable () -> Void

        init(move: @escaping @Sendable () -> Void) { self.move = move }

        var servicesRead: [String] { lock.withLock { asked } }

        func readGenericPassword(service: String) async -> KeychainRead {
            let first = lock.withLock { () -> Bool in
                asked.append(service)
                return asked.count == 1
            }
            if first { move() }
            return .notFound
        }
    }

    @Test func aFolderGoneWhileTheKeychainAnswersIsAskedNoMore() async throws {
        let fixture = NewAccountFolderCleanupTests()
        let home = fixture.machine.home
        let plan = try await fixture.creation.plan(provider: .claude, name: "moving", accounts: []).get()
        let tried = try TriedFolder.make(plan, creation: fixture.creation, maker: fixture.maker)
        // A second name for the same folder.
        fixture.machine.link(".claude-moving-link", to: tried.path)
        let keychain = MovingKeychain {
            try? FileManager.default.moveItem(atPath: home + "/.claude-moving", toPath: home + "/moved-away")
        }
        var environment = fixture.environment
        environment.keychain = keychain
        let flow = NewAccountFolder(creation: AccountCreation(environment: environment), maker: fixture.maker)
        let made = try #require(tried.folder.madeFolder)
        flow.takeOn(made)
        let run = try #require(flow.beginRun())
        let step = await flow.runEnded(run, CLILogin.Ended(outcome: .failed("x"), exitStatus: 1), provider: .claude, accounts: { [] })
        #expect(step == .ended(.failed("x"), trashed: false))
        #expect(keychain.servicesRead.count == 1)
        #expect(fixture.maker.trashed.isEmpty)
    }
}

/// An existing folder reached through a link is asked about under its
/// physical path as `realpath(3)` spells it too.
@Suite(.serialized, .timeLimit(.minutes(1))) struct PhysicalNameKeychainTests {
    /// The target's physical path and the Keychain name for it, worked out
    /// here, not by the product's own naming.
    static func physicalService(of target: String, home: String) throws -> (physical: String, service: String) {
        let resolved = try #require(realpath(target, nil))
        defer { free(resolved) }
        let physical = String(cString: resolved)
        return (physical, ClaudeKeychainService.name(home: physical, homeDirectory: home))
    }

    @Test(arguments: [true, false])
    func anAliasLoggedInUnderItsPhysicalNameIsRefused(loggedIn: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder("store")
        let target = fixture.machine.path("store")
        fixture.machine.link(".claude-display", to: target)
        let alias = fixture.machine.path(".claude-display")
        let (physical, service) = try Self.physicalService(of: target, home: fixture.machine.home)
        // Only the physical spelling: /private/… where Foundation drops /private.
        try #require(physical != URL(fileURLWithPath: alias).resolvingSymlinksInPath().path && physical != alias)
        if loggedIn { fixture.machine.keychain.items[service] = .found("{}") }
        let plan = await fixture.creation.plan(provider: .claude, name: "display", accounts: [])
        let refusal = await fixture.creation.loginRefusal(inFolder: alias, accounts: { [] })
        #expect(((try? plan.get()) == nil) == loggedIn)
        #expect((refusal == AddAccountSheet.alreadyLoggedIn) == loggedIn)
    }

    @Test(arguments: [true, false])
    func noCLIStartsInAnAliasLoggedInUnderItsPhysicalName(loggedIn: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder("store")
        let target = fixture.machine.path("store")
        fixture.machine.link(".claude-display", to: target)
        let tried = try await fixture.press(.claude, "display")
        let (_, service) = try Self.physicalService(of: target, home: fixture.machine.home)
        // Logged in under the physical name after the plan, before the start.
        if loggedIn { fixture.machine.keychain.items[service] = .found("{}") }
        fixture.terminal.exitCode = 1
        _ = await tried.run(tried.beginRun(), cli: CLILogin(environment: fixture.environment), accounts: { [] })
        #expect(fixture.terminal.requests.count == (loggedIn ? 0 : 1))
    }
}

/// The plan's and the start's look at an existing folder ask the Keychain name
/// by name, and a folder gone meanwhile is asked about no more.
@Suite(.serialized) struct ExistingFolderNamesRecheckTests {
    /// A folder `name` that links to `real` while `present` holds, and is
    /// gone otherwise.
    struct FolderListing: FileSystem {
        let name: String
        let real: String
        let present: Box<Bool>
        func presence(atPath path: String) -> PathPresence { fileExists(atPath: path) ? .present : .absent }
        func fileExists(atPath path: String) -> Bool { present.value == true && (path == name || path == real) }
        func isDirectory(atPath path: String) -> Bool { fileExists(atPath: path) }
        func resolvingSymlinks(inPath path: String) -> String { path == name && present.value == true ? real : path }
        func contentsOfDirectory(atPath path: String) throws -> [String] { [] }
        func symbolicLinkDestination(atPath path: String) -> String? { path == name && present.value == true ? real : nil }
        func contents(atPath path: String) throws -> Data { throw CocoaError(.fileReadNoSuchFile) }
        func createDirectory(atPath path: String) throws { throw CocoaError(.fileWriteNoPermission) }
        func writeAtomically(_ data: Data, toPath path: String) throws { throw CocoaError(.fileWriteNoPermission) }
    }

    @Test(arguments: [true, false])
    func aFolderGoneAfterTheFirstNameIsAskedNoMore(planning: Bool) async {
        let fixture = NewAccountFolderCleanupTests()
        let name = fixture.machine.path(".claude-display")
        let present = Box<Bool>()
        present.set(true)
        let keychain = HookKeychain { number in if number == 1 { present.set(false) } }
        var environment = fixture.environment
        environment.files = FolderListing(name: name, real: fixture.machine.path("store"), present: present)
        environment.keychain = keychain
        let creation = AccountCreation(environment: environment)
        if planning {
            _ = await creation.plan(provider: .claude, name: "display", accounts: [])
        } else {
            _ = await creation.loginRefusal(inFolder: name, accounts: { [] })
        }
        #expect(present.value == false)
        #expect(keychain.count == 1)
    }
}
