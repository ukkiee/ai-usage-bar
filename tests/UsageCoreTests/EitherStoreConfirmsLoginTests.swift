import Foundation
import Testing
@testable import UsageCore

/// A Claude login lands in the Keychain item, `.credentials.json`, or both.
/// A CLI that exited 0 logged in when either store holds an access token: an
/// empty `claudeAiOauth` in one store does not hide a token in the other,
/// though reading usage still picks one store (spec 4.10, AC-28, AC-30, AC-42).
@Suite(.serialized, .timeLimit(.minutes(1))) struct EitherStoreConfirmsLoginTests {
    enum Item: String, CaseIterable, Sendable {
        case none, empty, token, blocked
    }

    /// Keychain item, file, and whether that confirms the login.
    static let cases: [(Item, Item, Bool)] = [
        (.empty, .token, true),
        (.token, .empty, true),
        (.empty, .empty, false),
        (.token, .token, true),
        (.none, .empty, false),
        (.blocked, .token, false),
    ]

    static func write(keychain: Item, file: Item, home: String, machine: FakeMachine) {
        let service = ClaudeKeychainService.name(home: home, homeDirectory: machine.home)
        switch keychain {
        case .none: break
        case .empty: machine.keychain.items[service] = .found(#"{"claudeAiOauth":{}}"#)
        case .token: machine.keychainCredential(Claude.oauth(token: "keychain-token"), service: service)
        case .blocked: machine.keychain.items[service] = .blocked
        }
        switch file {
        case .none, .blocked: break
        case .empty: machine.writeJSON(["claudeAiOauth": [String: Any]()], to: home + "/.credentials.json")
        case .token: machine.writeJSON(["claudeAiOauth": Claude.oauth(token: "file-token")], to: home + "/.credentials.json")
        }
    }

    @Test(arguments: cases)
    func aLoginAgainCountsATokenInEitherStore(keychain: Item, file: Item, confirms: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder(".claude-again")
        let home = fixture.machine.path(".claude-again")
        let real = fixture.machine.files.resolvingSymlinks(inPath: home)
        let store = SettingsStore(environment: fixture.environment)
        try store.update { $0.removedFolders = [real] }
        fixture.terminal.login = { _ in Self.write(keychain: keychain, file: file, home: home, machine: fixture.machine) }
        let outcome = await CLILogin(environment: fixture.environment).run(.claude, home: home)
        let returned = try AccountRemoval(environment: fixture.environment).afterLogin(outcome, home: home)
        #expect(fixture.terminal.requests.count == 1)
        #expect((outcome == .loggedIn) == confirms)
        #expect(returned == confirms)
        #expect(store.load().removedFolders.contains(real) == !confirms)
    }

    @Test(arguments: cases)
    func aNewAccountCountsATokenInEitherStore(keychain: Item, file: Item, confirms: Bool) async throws {
        let fixture = NewAccountFolderCleanupTests()
        let tried = try await fixture.press(.claude, "either")
        fixture.terminal.login = { _ in Self.write(keychain: keychain, file: file, home: tried.path, machine: fixture.machine) }
        let step = await tried.run(tried.beginRun(), cli: CLILogin(environment: fixture.environment), accounts: { [] })
        #expect(fixture.terminal.requests.count == 1)
        #expect((step == .loggedIn) == confirms)
    }

    /// Guarding a folder stays the looser check: an empty item in either
    /// store, or a Keychain that could not be read, may still be a login.
    @Test(arguments: cases)
    func aFolderWithAnyItemMayStillHoldALogin(keychain: Item, file: Item, confirms: Bool) async {
        let fixture = NewAccountFolderCleanupTests()
        fixture.machine.makeFolder(".claude-held")
        let home = fixture.machine.path(".claude-held")
        Self.write(keychain: keychain, file: file, home: home, machine: fixture.machine)
        #expect(await AccountLogins.mayHoldLogin(.claude, home: home, environment: fixture.environment))
        #expect(await AccountLogins.confirmsLogin(.claude, home: home, environment: fixture.environment) == confirms)
    }
}
