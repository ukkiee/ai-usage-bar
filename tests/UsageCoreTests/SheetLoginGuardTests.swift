import Foundation
import Testing
@testable import UsageCore

/// The press of the new-account sheet makes nothing and starts no CLI in a
/// folder that holds, or may hold, a login of either service, judged as it is
/// just before the first link (spec 4.2, 4.14, AC-28): a Keychain item that is
/// there but does not parse counts as a login, and a login file or a listed
/// Account that appears while the Keychain is asked stops the press.
/// Not caught: a login written in the instant between that last look and the
/// first link, nor one written while the CLI runs.
@Suite(.timeLimit(.minutes(1))) struct SheetLoginGuardTests {
    let machine = FakeMachine()
    let maker = RecordingFolderMaker()

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.makeShared(".claude/settings.json")
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        machine.installCommand("codex", in: "/opt/homebrew/bin")
    }

    /// The press the way the flow runs it: the input is checked once more, then
    /// the Accounts the app lists by then go with the check's answer.
    func press(_ form: inout NewAccountForm, _ creation: AccountCreation, checkedWith before: [AccountSnapshot] = [], listedAfter after: [AccountSnapshot] = []) async throws -> AccountCreationPlan? {
        guard let pressed = form.submission else { return nil }
        let fresh = await creation.sheet(provider: pressed.provider, name: pressed.name, accounts: before)
        return try form.startLogin(after: fresh, for: pressed, accounts: after, creation: creation, maker: maker)
    }

    func checkedForm(_ provider: Provider, _ name: String, _ creation: AccountCreation) async -> NewAccountForm {
        var form = NewAccountForm()
        let typed = form.edit(provider: provider, name: name, accounts: [])
        form.accept(await creation.sheet(provider: provider, name: name, accounts: []), for: typed)
        return form
    }

    /// Every message the sheet shows under the name.
    func shown(_ sheet: AddAccountSheet) -> [String] {
        var messages = [sheet.problem].compactMap { $0 }
        if case .failed(let reason) = sheet.phase { messages.append(reason) }
        return messages
    }

    func expectRefused(_ sheet: AddAccountSheet, _ problem: String = AddAccountSheet.alreadyLoggedIn, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(sheet.problem == problem, sourceLocation: sourceLocation)
        #expect(!sheet.canLogIn, sourceLocation: sourceLocation)
        #expect(sheet.plan == nil, sourceLocation: sourceLocation)
    }

    // MARK: a Keychain item that is there

    static let unreadable: [KeychainRead] = [.found(#"{"claudeAiOauth":{"accessToken":"#), .blocked, .failed("security exited 1")]

    @Test(arguments: unreadable)
    func aKeychainItemThatIsThereButNotReadStopsThePress(_ read: KeychainRead) async throws {
        machine.makeFolder(".claude-work")
        let creation = AccountCreation(environment: machine.environment)
        var form = await checkedForm(.claude, "work", creation)
        try #require(form.sheet.canLogIn)
        machine.keychain.items[ClaudeKeychainService.name(home: machine.path(".claude-work"), homeDirectory: machine.home)] = read

        let started = try await press(&form, creation)

        #expect(started == nil)                     // no CLI
        #expect(maker.log.isEmpty)                  // no link
        expectRefused(form.sheet)
        expectRefused(await creation.sheet(provider: .claude, name: "work", accounts: []))
    }

    @Test func noKeychainItemAndNoLoginFileLetsThePressGoAhead() async throws {
        machine.makeFolder(".claude-work")
        let creation = AccountCreation(environment: machine.environment)
        var form = await checkedForm(.claude, "work", creation)
        try #require(form.sheet.canLogIn)

        let started = try await press(&form, creation)

        #expect(started?.folder == machine.path(".claude-work"))
        #expect(maker.log == [.link(machine.path(".claude-work/settings.json"), to: machine.path(".claude/settings.json"))])
    }

    // MARK: what appears while the Keychain is asked

    /// The Keychain answers the press's check only after the login file is
    /// written, so the file appears during that lookup.
    @Test(arguments: ["auth.json", ".credentials.json"])
    func aLoginFileWrittenWhileTheKeychainIsAskedStopsThePress(_ loginFile: String) async throws {
        machine.makeFolder(".claude-work")
        let keychain = KeychainThatActsFirst(machine.keychain)
        var environment = machine.environment
        environment.keychain = keychain
        let creation = AccountCreation(environment: environment)
        var form = await checkedForm(.claude, "work", creation)
        try #require(form.sheet.canLogIn)
        keychain.beforeNextRead { [machine] in
            if loginFile == "auth.json" { machine.makeCodexAccount(".claude-work") } else { machine.makeClaudeAccount(".claude-work") }
        }

        let started = try await press(&form, creation)

        try #require(keychain.acted == 1)           // written during the lookup
        #expect(started == nil)
        #expect(maker.log.isEmpty)
        expectRefused(form.sheet)
    }

    /// A folder added by hand, with the new name a link to it, becomes listed
    /// while the press's check runs: the Accounts the app lists by then stop
    /// the press. Its Keychain item is gone by the checks, which would refuse
    /// it under its real path on their own (`AliasKeychainTests`).
    @Test func anAccountListedWhileThePressIsCheckedStopsIt() async throws {
        machine.makeKeychainClaudeAccount("work")
        _ = try SettingsStore(environment: machine.environment).update { $0.addFolder(machine.path("work")) }
        machine.symlink(".claude-test", to: machine.path("work"))
        let listed = await machine.restore().accounts
        try #require(listed.contains { $0.home == machine.path("work") })
        machine.keychain.items = [:]
        let creation = AccountCreation(environment: machine.environment)
        var form = await checkedForm(.claude, "test", creation)
        try #require(form.sheet.canLogIn)

        let started = try await press(&form, creation, checkedWith: [], listedAfter: listed)

        #expect(started == nil)
        #expect(maker.log.isEmpty)
        expectRefused(form.sheet)
    }

    // MARK: what the sheet says

    @Test func aSecondPressThatStartsTheLoginDropsTheAskToPressAgain() async throws {
        let creation = AccountCreation(environment: machine.environment)
        var form = await checkedForm(.codex, "aaa", creation)
        try #require(form.sheet.canLogIn)
        machine.makeShared(".codex/config.toml")
        #expect(try await press(&form, creation) == nil)
        try #require(form.sheet.problem == AddAccountSheet.planChanged)

        let started = try await press(&form, creation)
        form.setPhase(.running)                     // what the flow does as the CLI starts

        #expect(started != nil)                     // the CLI starts once
        #expect(shown(form.sheet).isEmpty)          // only the waiting text is left
        #expect(form.sheet.phase == .running)
    }

    /// The CLI was missing, came back for the check after the try, and is gone
    /// again on the press: one reason, the button off.
    @Test func aCommandMissingAgainOnTheRetryIsShownOnce() async throws {
        let creation = AccountCreation(environment: machine.environment)
        let reason = AddAccountSheet.commandMissing(.codex)
        machine.makeFolder(".codex-test")
        var form = NewAccountForm()
        form.edit(provider: .codex, name: "test", accounts: [])
        form.loginFailed(reason)
        let again = form.edit(provider: .codex, name: "test", accounts: [])
        form.accept(await creation.sheet(provider: .codex, name: "test", accounts: [], phase: form.sheet.phase), for: again)
        try #require(form.sheet.canLogIn)
        try FileManager.default.removeItem(atPath: machine.files.systemRoot + "/opt/homebrew/bin/codex")

        let started = try await press(&form, creation)

        #expect(started == nil)
        #expect(shown(form.sheet) == [reason])
        #expect(!form.sheet.canLogIn)
    }

    /// A link at the new folder's name whose target cannot be looked at is not
    /// known to be a file.
    @Test func aFolderLinkWhoseTargetCannotBeLookedAtIsNotCalledAFile() async throws {
        machine.makeShared("private/shared", folder: true)
        machine.symlink(".codex-test", to: machine.path("private/shared"))
        let creation = AccountCreation(environment: machine.environment)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: machine.path("private"))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: machine.path("private")) }

        expectRefused(await creation.sheet(provider: .codex, name: "test", accounts: []), AddAccountSheet.folderUnknown)
    }

    @Test func aFolderLinkToAFileIsCalledAFile() async throws {
        machine.makeShared("private/file")
        machine.symlink(".codex-test", to: machine.path("private/file"))
        let creation = AccountCreation(environment: machine.environment)

        expectRefused(await creation.sheet(provider: .codex, name: "test", accounts: []), AddAccountSheet.notAFolder)
    }
}

/// The fake Keychain, running a one-off action before it answers the next read.
final class KeychainThatActsFirst: KeychainReader, @unchecked Sendable {
    private let base: FakeKeychain
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    private var count = 0

    init(_ base: FakeKeychain) { self.base = base }

    var acted: Int { lock.withLock { count } }

    func beforeNextRead(_ action: @escaping @Sendable () -> Void) { lock.withLock { self.action = action } }

    func readGenericPassword(service: String) async -> KeychainRead {
        let action: (@Sendable () -> Void)? = lock.withLock {
            defer { self.action = nil }
            if self.action != nil { count += 1 }
            return self.action
        }
        action?()
        return await base.readGenericPassword(service: service)
    }
}
