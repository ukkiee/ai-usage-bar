import Foundation
import Testing
@testable import UsageCore

/// A new Account's login never starts in a folder that may hold a login of
/// either service (read or not, or not known to be there or not), nor in the
/// real folder of a listed Account (spec 4.10, 4.14, AC-28·29). The sheet's
/// check and the press run the same check, so both are covered by it.
@Suite(.timeLimit(.minutes(1))) struct LoggedInFolderTests {
    let machine = FakeMachine()
    let maker = RecordingFolderMaker()

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        machine.installCommand("codex", in: "/opt/homebrew/bin")
    }

    var creation: AccountCreation { AccountCreation(environment: machine.environment) }
    var store: SettingsStore { SettingsStore(environment: machine.environment) }

    func check(_ provider: Provider, _ name: String) async -> AddAccountSheet {
        await creation.sheet(provider: provider, name: name, accounts: machine.restore().accounts)
    }

    /// What the button does, the way the app runs it: the input is checked once
    /// more after the press, then the plan whose CLI would start comes back, or nil.
    func pressLogIn(_ form: inout NewAccountForm) async throws -> AccountCreationPlan? {
        guard let pressed = form.submission else { return nil }
        let fresh = await check(pressed.provider, pressed.name)
        return try await form.startLogin(after: fresh, for: pressed, accounts: machine.restore().accounts, creation: creation, maker: maker)
    }

    func checkedForm(_ provider: Provider, _ name: String) async -> NewAccountForm {
        var form = NewAccountForm()
        let typed = form.edit(provider: provider, name: name, accounts: [])
        form.accept(await check(provider, name), for: typed)
        return form
    }

    func permissions(_ mode: Int, _ path: String) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    func expectRefused(_ sheet: AddAccountSheet, _ problem: String = "이미 로그인된 폴더예요", sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(sheet.problem == problem, sourceLocation: sourceLocation)
        #expect(!sheet.canLogIn, sourceLocation: sourceLocation)
        #expect(sheet.plan == nil, sourceLocation: sourceLocation)
    }

    // MARK: a login of the other service

    /// A Codex folder added by hand under a Claude-looking name.
    @Test func aFolderAddedByHandForTheOtherServiceIsRefused() async throws {
        machine.makeCodexAccount(".claude-test", token: "added")
        _ = try store.update { $0.addFolder(machine.path(".claude-test")) }
        let accounts = await machine.restore().accounts
        try #require(accounts.contains { $0.home == machine.path(".claude-test") && $0.provider == .codex })
        let auth = machine.path(".claude-test/auth.json")
        let before = try Data(contentsOf: URL(fileURLWithPath: auth))

        let sheet = await creation.sheet(provider: .claude, name: "test", accounts: accounts)

        expectRefused(sheet)
        var form = NewAccountForm()
        let typed = form.edit(provider: .claude, name: "test", accounts: accounts)
        form.accept(sheet, for: typed)
        #expect(try await pressLogIn(&form) == nil)
        #expect(maker.log.isEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: auth)) == before)
    }

    @Test func aClaudeLoginInTheKeychainStopsACodexAccountInThatFolder() async {
        machine.makeKeychainClaudeAccount(".codex-test")

        expectRefused(await check(.codex, "test"))
    }

    // MARK: a login that is there but cannot be read

    @Test(arguments: [Provider.codex, .claude])
    func aLoginFileThatAppearsUnreadableAfterTheCheckStopsThePress(provider: Provider) async throws {
        let folder = "." + provider.rawValue + "-work"
        machine.makeFolder(folder)
        var form = await checkedForm(provider, "work")
        try #require(form.sheet.canLogIn)
        let file = machine.path(folder) + (provider == .codex ? "/auth.json" : "/.credentials.json")
        if provider == .codex { machine.makeCodexAccount(folder, token: "someone-else") } else { machine.makeClaudeAccount(folder, token: "someone-else") }
        let before = try Data(contentsOf: URL(fileURLWithPath: file))
        try permissions(0o000, file)
        defer { try? permissions(0o600, file) }

        let started = try await pressLogIn(&form)

        #expect(started == nil)                     // the CLI is not started
        #expect(maker.log.isEmpty)
        expectRefused(form.sheet)
        try permissions(0o600, file)
        #expect(try Data(contentsOf: URL(fileURLWithPath: file)) == before)
    }

    @Test func aLoginFileThatPointsNowhereStillCounts() async {
        machine.makeFolder(".codex-work")
        machine.link(".codex-work/auth.json", to: machine.home + "/gone/auth.json")

        expectRefused(await check(.codex, "work"))
    }

    @Test func aFolderThatCannotBeSearchedIsRefused() async throws {
        machine.makeFolder(".codex-work")
        try permissions(0o000, machine.path(".codex-work"))
        defer { try? permissions(0o755, machine.path(".codex-work")) }

        expectRefused(await check(.codex, "work"))
    }

    /// The home itself may not be searched: whether the folder is there is unknown.
    @Test func aFolderNotKnownToBeThereOrNotIsRefused() async throws {
        let accounts = await machine.restore().accounts
        try permissions(0o600, machine.home)
        defer { try? permissions(0o755, machine.home) }

        let sheet = await creation.sheet(provider: .codex, name: "work", accounts: accounts)

        expectRefused(sheet, "폴더를 확인하지 못했어요")
    }

    // MARK: a listed Account under another name

    /// A Claude login kept in the Keychain under its real path, added by hand,
    /// and a link with a new Account's name to it: neither service's files nor
    /// the Keychain item of the link's path say it is logged in.
    @Test(arguments: [Provider.claude, .codex])
    func theRealFolderOfAListedAccountIsRefusedUnderAnotherName(provider: Provider) async throws {
        machine.makeKeychainClaudeAccount("work")
        _ = try store.update { $0.addFolder(machine.path("work")) }
        machine.symlink("." + provider.rawValue + "-test", to: machine.path("work"))
        let accounts = await machine.restore().accounts
        try #require(accounts.contains { $0.home == machine.path("work") })

        expectRefused(await creation.sheet(provider: provider, name: "test", accounts: accounts))
    }
}

/// What the sheet says after a press that made nothing, or a try that failed.
@Suite(.timeLimit(.minutes(1))) struct NewAccountPressNoticeTests {
    let machine = FakeMachine()
    let maker = RecordingFolderMaker()

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        machine.installCommand("codex", in: "/opt/homebrew/bin")
    }

    var creation: AccountCreation { AccountCreation(environment: machine.environment) }

    func check(_ provider: Provider, _ name: String, phase: AddAccountSheet.Phase = .editing) async -> AddAccountSheet {
        await creation.sheet(provider: provider, name: name, accounts: machine.restore().accounts, phase: phase)
    }

    func pressLogIn(_ form: inout NewAccountForm) async throws -> AccountCreationPlan? {
        guard let pressed = form.submission else { return nil }
        let fresh = await check(pressed.provider, pressed.name)
        return try await form.startLogin(after: fresh, for: pressed, accounts: machine.restore().accounts, creation: creation, maker: maker)
    }

    /// Every message the sheet shows under the name.
    func shown(_ sheet: AddAccountSheet) -> [String] {
        var messages = [sheet.problem].compactMap { $0 }
        if case .failed(let reason) = sheet.phase { messages.append(reason) }
        return messages
    }

    /// The press found another plan (a shared target appeared): nothing is made,
    /// the sheet says so, and the next press goes ahead.
    @Test func aPlanThatChangedSinceTheCheckAsksForAnotherPress() async throws {
        var form = NewAccountForm()
        let typed = form.edit(provider: .claude, name: "aaa", accounts: [])
        form.accept(await check(.claude, "aaa"), for: typed)
        try #require(form.loginPlan?.links.contains { $0.name == "projects" } == false)
        machine.makeShared(".claude/projects", folder: true)

        let first = try await pressLogIn(&form)

        #expect(first == nil)                       // no CLI on the first press
        #expect(maker.log.isEmpty)
        #expect(shown(form.sheet) == ["폴더 상태가 바뀌었어요. 확인하고 다시 눌러 주세요"])
        #expect(form.sheet.canLogIn)

        let second = try await pressLogIn(&form)

        #expect(second?.links.contains { $0.name == "projects" } == true)   // the CLI starts once
        #expect(maker.log.first == .folder(machine.path(".claude-aaa")))
    }

    /// The CLI went missing during the try: the check after it says the same.
    @Test func aFailureTheNextCheckAlsoReportsIsShownOnce() async throws {
        var form = NewAccountForm()
        let typed = form.edit(provider: .codex, name: "aaa", accounts: [])
        form.accept(await check(.codex, "aaa"), for: typed)
        try FileManager.default.removeItem(atPath: machine.files.systemRoot + "/opt/homebrew/bin/codex")
        form.loginFailed(AddAccountSheet.commandMissing(.codex))

        // The flow checks the same input again, keeping the failure.
        let again = form.edit(provider: .codex, name: "aaa", accounts: [])
        let taken = form.accept(await check(.codex, "aaa", phase: form.sheet.phase), for: again)

        #expect(taken)
        #expect(shown(form.sheet) == [AddAccountSheet.commandMissing(.codex)])
        #expect(!form.sheet.canLogIn)
    }

    @Test func changingTheInputAfterAFailedTryDropsItsFailure() async throws {
        var form = NewAccountForm()
        let typed = form.edit(provider: .codex, name: "aaa", accounts: [])
        form.accept(await check(.codex, "aaa"), for: typed)
        form.loginFailed("codex 로그인이 끝나지 않았어요")
        let again = form.edit(provider: .codex, name: "aaa", accounts: [])
        form.accept(await check(.codex, "aaa", phase: form.sheet.phase), for: again)
        try #require(shown(form.sheet) == ["codex 로그인이 끝나지 않았어요"])

        form.edit(provider: .claude, name: "aaa", accounts: [])

        #expect(shown(form.sheet).isEmpty)
        form.edit(provider: .claude, name: "aab", accounts: [])
        #expect(form.sheet.phase == .editing)
    }
}
