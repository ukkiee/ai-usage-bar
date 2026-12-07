import Foundation
import Testing
@testable import UsageCore

/// The new-account sheet between keystrokes (spec 4.10, AC-28): the login
/// button and Return act only on a check of the edit the sheet shows now, and
/// only while the folder still has no login. Checks are answered here in the
/// order a slow one would arrive. Not covered: that the real text field reports
/// every edit and the real Return key reaches the flow (B3).
@Suite(.timeLimit(.minutes(1))) struct NewAccountFormTests {
    let machine = FakeMachine()
    let maker = RecordingFolderMaker()

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        machine.installCommand("codex", in: "/opt/homebrew/bin")
    }

    var creation: AccountCreation { AccountCreation(environment: machine.environment) }

    func check(_ provider: Provider, _ name: String) async -> AddAccountSheet {
        await creation.sheet(provider: provider, name: name, accounts: machine.restore().accounts)
    }

    func edit(_ form: inout NewAccountForm, _ provider: Provider, _ name: String) -> NewAccountForm.Check {
        form.edit(provider: provider, name: name, accounts: [])
    }

    /// What the button does, the way the app runs it: the input is checked once
    /// more after the press, then the folder it made and the CLI it would start
    /// come back, or nil.
    func pressLogIn(_ form: inout NewAccountForm, maker: any AccountFolderMaker) async throws -> AccountCreationPlan? {
        guard let pressed = form.submission else { return nil }
        let fresh = await check(pressed.provider, pressed.name)
        return try await form.startLogin(after: fresh, for: pressed, accounts: machine.restore().accounts, creation: creation, maker: maker)
    }

    func pressLogIn(_ form: inout NewAccountForm) async throws -> AccountCreationPlan? {
        try await pressLogIn(&form, maker: maker)
    }

    @Test func typingANewNameTurnsTheButtonOffUntilThatNamesCheckAnswers() async throws {
        let answerA = await check(.claude, "aaa")
        var form = NewAccountForm()
        let editA = edit(&form, .claude, "aaa")
        let taken1 = form.accept(answerA, for: editA)
        #expect(taken1)
        #expect(form.loginPlan?.folder == machine.path(".claude-aaa"))

        let editB = edit(&form, .claude, "bbb")
        let answerB = await check(.claude, "bbb")      // held: not yet given to the form

        #expect(form.sheet.name == "bbb")
        #expect(!form.sheet.canLogIn)
        #expect(form.loginPlan == nil)
        #expect(try await pressLogIn(&form) == nil)
        #expect(maker.log.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: machine.path(".claude-aaa")))

        let taken2 = form.accept(answerB, for: editB)

        #expect(taken2)
        let started = try #require(try await pressLogIn(&form))

        #expect(started.provider == .claude)
        #expect(started.folder == machine.path(".claude-bbb"))
        #expect(maker.log.first == .folder(machine.path(".claude-bbb")))
        #expect(!maker.log.contains(.folder(machine.path(".claude-aaa"))))
    }

    @Test func aLateAnswerForAnEarlierNameIsDropped() async throws {
        var form = NewAccountForm()
        let editA = edit(&form, .claude, "aaa")
        let late = await check(.claude, "aaa")
        _ = edit(&form, .claude, "bbb")

        let taken3 = form.accept(late, for: editA)

        #expect(!taken3)

        #expect(form.sheet.name == "bbb")
        #expect(form.sheet.plan == nil)
        #expect(form.loginPlan == nil)
        #expect(try await pressLogIn(&form) == nil)
        #expect(maker.log.isEmpty)
    }

    @Test func switchingTheServiceTurnsTheButtonOffUntilThatServicesCheckAnswers() async throws {
        var form = NewAccountForm()
        let claudeEdit = edit(&form, .claude, "work")
        let taken4 = form.accept(await check(.claude, "work"), for: claudeEdit)
        #expect(taken4)
        #expect(form.loginPlan?.provider == .claude)

        let codexEdit = edit(&form, .codex, "work")
        let lateClaude = await check(.claude, "work")

        #expect(form.loginPlan == nil)
        #expect(try await pressLogIn(&form) == nil)
        let taken5 = form.accept(lateClaude, for: codexEdit)
        #expect(!taken5)
        #expect(try await pressLogIn(&form) == nil)
        #expect(maker.log.isEmpty)

        let taken6 = form.accept(await check(.codex, "work"), for: codexEdit)

        #expect(taken6)
        let started = try #require(try await pressLogIn(&form))

        #expect(started.provider == .codex)
        #expect(started.folder == machine.path(".codex-work"))
        #expect(maker.log.first == .folder(machine.path(".codex-work")))
        #expect(!FileManager.default.fileExists(atPath: machine.path(".claude-work")))
    }

    /// After a failed try that keeps its folder (one that was there before, or
    /// one that may hold a login) the folder exists: the plan made before it
    /// would make it again, so the same name waits for its new check too.
    @Test func checkingTheSameNameAgainAlsoWaitsForTheNewAnswer() async throws {
        var form = NewAccountForm()
        let first = edit(&form, .claude, "aaa")
        let taken7 = form.accept(await check(.claude, "aaa"), for: first)
        #expect(taken7)

        form.setPhase(.failed("로그인하지 못했어요"))
        _ = edit(&form, .claude, "aaa")

        #expect(form.loginPlan == nil)
        #expect(form.sheet.phase == .failed("로그인하지 못했어요"))
    }

    @Test func whileTheCLIRunsNoAnswerReplacesTheSheet() async throws {
        var form = NewAccountForm()
        let editA = edit(&form, .claude, "aaa")
        let answer = await check(.claude, "aaa")
        form.setPhase(.running)

        let taken8 = form.accept(answer, for: editA)

        #expect(!taken8)
        #expect(form.sheet.phase == .running)
        #expect(form.loginPlan == nil)
    }
}

// MARK: - The edit, not the text

extension NewAccountFormTests {
    /// "K" and the Kelvin sign "\u{212A}" are one Swift string but only the first
    /// is a name discovery takes: the answer for one never stands for the other.
    @Test func anAnswerForANameThatLooksTheSameDoesNotPassTheNameTypedNow() async throws {
        let kelvin = "\u{212A}"
        #expect("K" == kelvin)                      // why the edit, not the text, is compared
        var form = NewAccountForm()
        let ascii = edit(&form, .claude, "K")
        let answerASCII = await check(.claude, "K")
        #expect(answerASCII.canLogIn)

        let typed = edit(&form, .claude, kelvin)
        let takenForKelvin = form.accept(answerASCII, for: typed)
        let takenForOldEdit = form.accept(answerASCII, for: ascii)

        #expect(!takenForKelvin)
        #expect(!takenForOldEdit)
        #expect(form.loginPlan == nil)
        #expect(try await pressLogIn(&form) == nil)
        #expect(maker.log.isEmpty)

        let ownAnswer = form.accept(await check(.claude, kelvin), for: typed)

        #expect(ownAnswer)
        #expect(form.sheet.problem == AddAccountSheet.nameRule)
        #expect(!form.sheet.canLogIn)
        #expect(try await pressLogIn(&form) == nil)
        #expect(maker.log.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: machine.home).filter { $0.hasPrefix(".claude-") }.isEmpty)
    }

    /// A → B → A: the answer asked for the first A arrives last. The sheet shows
    /// A again, but that answer belongs to an edit that is gone.
    @Test func anAnswerForAnEarlierEditOfTheSameNameIsDropped() async throws {
        var form = NewAccountForm()
        let firstA = edit(&form, .claude, "aaa")
        let lateA = await check(.claude, "aaa")
        _ = edit(&form, .claude, "bbb")
        _ = edit(&form, .claude, "aaa")

        let taken = form.accept(lateA, for: firstA)

        #expect(!taken)
        #expect(form.loginPlan == nil)
        #expect(try await pressLogIn(&form) == nil)
        #expect(maker.log.isEmpty)
    }

    // MARK: Pressing the button checks the folder again

    /// The folder was checked without a login; one appears before the press.
    @Test func aLoginThatAppearsAfterTheCheckStopsThePress() async throws {
        machine.makeFolder(".codex-work")
        var form = NewAccountForm()
        let typed = edit(&form, .codex, "work")
        let taken = form.accept(await check(.codex, "work"), for: typed)
        #expect(taken)
        #expect(form.sheet.canLogIn)
        machine.makeCodexAccount(".codex-work", token: "someone-else")
        let auth = machine.path(".codex-work") + "/auth.json"
        let before = try Data(contentsOf: URL(fileURLWithPath: auth))

        let started = try await pressLogIn(&form)

        #expect(started == nil)                     // the CLI is not started
        #expect(maker.log.isEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: auth)) == before)
        #expect(form.sheet.problem == AddAccountSheet.alreadyLoggedIn)
        #expect(!form.sheet.canLogIn)
        #expect(form.loginPlan == nil)
    }

    @Test func aCLIThatWentMissingAfterTheCheckTurnsTheButtonOff() async throws {
        var form = NewAccountForm()
        let typed = edit(&form, .claude, "aaa")
        let taken = form.accept(await check(.claude, "aaa"), for: typed)
        #expect(taken)
        try FileManager.default.removeItem(atPath: machine.files.systemRoot + "/opt/homebrew/bin/claude")

        let started = try await pressLogIn(&form)

        #expect(started == nil)
        #expect(maker.log.isEmpty)
        #expect(form.sheet.problem == AddAccountSheet.commandMissing(.claude))
        #expect(!form.sheet.canLogIn)
    }

    /// A login that ends because the CLI is gone leaves the button off.
    @Test func aLoginEndedByAMissingCLILeavesTheButtonOff() async throws {
        var form = NewAccountForm()
        let typed = edit(&form, .claude, "aaa")
        let taken = form.accept(await check(.claude, "aaa"), for: typed)
        #expect(taken)

        form.loginFailed(AddAccountSheet.commandMissing(.claude))

        #expect(!form.sheet.canLogIn)
        #expect(form.loginPlan == nil)
        #expect(form.sheet.phase == .failed(AddAccountSheet.commandMissing(.claude)))
    }

    // MARK: A try that could not make everything

    /// The first link is made, then something takes the second's place before it
    /// is: the try fails, the button waits for a new check, and the next try keeps
    /// the first link and makes only what is still missing.
    @Test func aTryThatMadeSomeLinksIsRetriedWithOnlyTheMissingOnes() async throws {
        for name in AccountCreation.defaultLinks[.claude]! { machine.makeShared(".claude/" + name, folder: !name.hasSuffix(".json")) }
        let folder = machine.path(".claude-aaa")
        let racing = RacingFolderMaker(base: maker, blocking: folder + "/plugins")
        var form = NewAccountForm()
        let typed = edit(&form, .claude, "aaa")
        let taken = form.accept(await check(.claude, "aaa"), for: typed)
        #expect(taken)
        #expect(form.loginPlan?.links.map(\.name) == ["settings.json", "plugins", "projects", "skills", "output-styles"])

        await #expect(throws: (any Error).self) { try await pressLogIn(&form, maker: racing) }

        #expect(form.loginPlan == nil)
        #expect(!form.sheet.canLogIn)
        #expect(form.sheet.phase == .failed(AddAccountSheet.folderFailed))
        #expect(try await pressLogIn(&form) == nil)
        let firstTry = maker.log.count

        let again = edit(&form, .claude, "aaa")
        let retaken = form.accept(await check(.claude, "aaa"), for: again)
        #expect(retaken)
        let started = try #require(try await pressLogIn(&form))

        #expect(started.folder == folder)
        #expect(!started.createsFolder)
        #expect(Array(maker.log.dropFirst(firstTry)) == ["projects", "skills", "output-styles"].map { .link(folder + "/" + $0, to: machine.home + "/.claude/" + $0) })
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: folder + "/settings.json") == machine.home + "/.claude/settings.json")
        #expect(try String(contentsOfFile: folder + "/plugins", encoding: .utf8) == "someone else's")
    }

    // MARK: What the input alone decides

    /// While a check runs, the folder and the service's hint follow the input at
    /// once and the previous check's problem goes.
    @Test func theFolderAndHintFollowTheInputBeforeItsCheckAnswers() async throws {
        machine.makeClaudeAccount(".claude-work")
        var form = NewAccountForm()
        let claudeEdit = edit(&form, .claude, "work")
        let taken = form.accept(await check(.claude, "work"), for: claudeEdit)
        #expect(taken)
        #expect(form.sheet.problem == AddAccountSheet.alreadyLoggedIn)
        #expect(form.sheet.hint.contains("사용자 MCP"))

        let accounts = await machine.restore().accounts
        _ = form.edit(provider: .codex, name: "work", accounts: accounts)

        #expect(form.sheet.provider == .codex)
        #expect(form.sheet.folderText == "폴더: ~/.codex-work")
        #expect(!form.sheet.hint.contains("사용자 MCP"))
        #expect(form.sheet.problem == nil)
        let codexHint = await check(.codex, "work").hint
        #expect(form.sheet.hint == codexHint)

        _ = form.edit(provider: .codex, name: "wo rk", accounts: [])

        #expect(form.sheet.folderText == "폴더: ~/.codex-wo rk")
        #expect(form.sheet.problem == AddAccountSheet.nameRule)
    }
}

/// Makes what `base` makes, but once the first link is made something else
/// takes `blocking`'s place: another program writing there between the check
/// and the press.
final class RacingFolderMaker: AccountFolderMaker, @unchecked Sendable {
    let base: RecordingFolderMaker
    let blocking: String
    private let lock = NSLock()
    private var raced = false

    init(base: RecordingFolderMaker, blocking: String) {
        self.base = base
        self.blocking = blocking
    }

    func createDirectory(atPath path: String) throws { try base.createDirectory(atPath: path) }

    func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
        try base.createSymbolicLink(atPath: path, withDestinationPath: destination)
        let first = lock.withLock { () -> Bool in defer { raced = true }; return !raced }
        if first { try Data("someone else's".utf8).write(to: URL(fileURLWithPath: blocking)) }
    }
}
