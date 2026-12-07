import Foundation
import Testing
@testable import UsageCore

/// The new-account sheet (spec 4.10, AC-28): the name rule, the folder it
/// previews, and the folder and shared links planned before anything is made.
@Suite(.timeLimit(.minutes(1))) struct AccountCreationTests {
    let machine = FakeMachine()

    init() {
        machine.makeClaudeAccount(".claude", token: "main")
        machine.makeCodexAccount(".codex", token: "cx")
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        machine.installCommand("codex", in: "/opt/homebrew/bin")
    }

    var creation: AccountCreation { AccountCreation(environment: machine.environment) }

    func accounts() async -> [AccountSnapshot] { await machine.restore().accounts }

    func sheet(_ provider: Provider, _ name: String) async -> AddAccountSheet {
        await creation.sheet(provider: provider, name: name, accounts: accounts())
    }

    func sheet(_ name: String) async -> AddAccountSheet { await sheet(.claude, name) }

    /// `.claude-sub` linked the way the measured one is (spec 12), plus a link
    /// whose target is gone and a link to the user's own MCP file.
    func makeClaudeSub(_ folder: String = ".claude-sub") {
        machine.makeClaudeAccount(folder)
        for name in ["settings.json", "plugins", "projects", "output-styles", "skills"] {
            machine.makeShared(".claude/" + name, folder: name != "settings.json")
            machine.link(folder + "/" + name, to: machine.home + "/.claude/" + name)
        }
        machine.link(folder + "/old-commands", to: machine.home + "/.claude/commands")
        machine.makeShared(".claude.json")
        machine.link(folder + "/.claude.json", to: machine.home + "/.claude.json")
    }

    // MARK: name and preview

    @Test func aNameOfLettersDigitsDashesAndUnderscoresIsAccepted() async {
        let sheet = await sheet("Test_2-b")

        #expect(sheet.problem == nil)
        #expect(sheet.canLogIn)
        #expect(sheet.folderText == "폴더: ~/.claude-Test_2-b")
    }

    @Test(arguments: ["te st", "테스트", "a/b", "a.b", "..", "x~"])
    func aNameWithAnyOtherCharacterIsRefused(name: String) async {
        let sheet = await sheet(name)

        #expect(sheet.problem == "이름은 영문·숫자·-·_만 쓸 수 있어요")
        #expect(!sheet.canLogIn)
    }

    @Test func anEmptyNameTurnsTheButtonOffWithoutScolding() async {
        let sheet = await sheet("")

        #expect(sheet.problem == nil)
        #expect(!sheet.canLogIn)
        #expect(sheet.folderText == "폴더: ~/.claude-")
    }

    @Test func theCodexSheetPreviewsACodexFolder() async {
        let sheet = await sheet(.codex, "work")

        #expect(sheet.folderText == "폴더: ~/.codex-work")
        #expect(sheet.canLogIn)
    }

    @Test func theHintNamesTheSecondaryAccountWhoseLinksAreCopied() async {
        makeClaudeSub()

        #expect(await sheet("test").hint == "설정·스킬·플러그인은 claude-sub처럼 기본 계정과 공유해요. 사용자 MCP는 따로 등록해야 해요.")
        #expect(await sheet(.codex, "test").hint == "설정·스킬·플러그인은 기본 계정과 공유해요.")
    }

    // MARK: CLI

    @Test func withoutTheCommandTheSheetSaysSoAndTheButtonIsOff() async throws {
        try FileManager.default.removeItem(atPath: machine.files.systemRoot + "/opt/homebrew/bin/codex")

        let codex = await sheet(.codex, "work")
        let claude = await sheet(.claude, "work")

        #expect(codex.problem == "codex 명령을 찾지 못했어요")
        #expect(!codex.canLogIn)
        #expect(claude.problem == nil)
    }

    // MARK: the link plan

    @Test func theNewFolderGetsTheSecondaryAccountsLinksByTheSameNameAndTarget() async throws {
        makeClaudeSub()

        let plan = try #require(await sheet("test").plan)

        #expect(plan.folder == machine.home + "/.claude-test")
        #expect(plan.createsFolder)
        #expect(plan.sharedFrom == "claude-sub")
        #expect(plan.links == ["output-styles", "plugins", "projects", "settings.json", "skills"].map {
            PlannedLink(name: $0, destination: machine.home + "/.claude/" + $0)
        })
        #expect(plan.skipped == [
            SkippedLink(name: ".claude.json", destination: machine.home + "/.claude.json", reason: .userMCP),
            SkippedLink(name: "old-commands", destination: machine.home + "/.claude/commands", reason: .targetMissing),
        ])
    }

    @Test func aRelativeLinkIsCopiedAsWritten() async throws {
        machine.makeClaudeAccount(".claude-sub")
        machine.makeShared(".claude/skills", folder: true)
        machine.link(".claude-sub/skills", to: "../.claude/skills")

        let plan = try #require(await sheet("test").plan)

        #expect(plan.links == [PlannedLink(name: "skills", destination: "../.claude/skills")])
    }

    @Test func theFirstSecondaryAccountInTheUsersOrderIsCopied() async throws {
        makeClaudeSub(".claude-sub")
        machine.makeClaudeAccount(".claude-alt")
        machine.makeShared(".claude/agents", folder: true)
        machine.link(".claude-alt/agents", to: machine.home + "/.claude/agents")
        _ = await accounts()
        try SettingsStore(environment: machine.environment).update { settings in
            settings.order = [".claude", ".claude-alt", ".claude-sub", ".codex"].map(machine.path)
        }

        let plan = try #require(await sheet("test").plan)

        #expect(plan.sharedFrom == "claude-alt")
        #expect(plan.links.map(\.name) == ["agents"])
    }

    @Test func withNoSecondaryAccountTheDefaultClaudeListIsLinkedWhereItsTargetExists() async throws {
        machine.makeShared(".claude/settings.json")
        machine.makeShared(".claude/skills", folder: true)
        machine.makeShared(".claude/plugins", folder: true)

        let plan = try #require(await sheet("test").plan)

        #expect(plan.sharedFrom == nil)
        #expect(plan.links.map(\.name) == ["settings.json", "plugins", "skills"])
        #expect(plan.links.allSatisfy { $0.destination == machine.home + "/.claude/" + $0.name })
        #expect(plan.skipped.map(\.name) == ["projects", "output-styles"])
        #expect(plan.skipped.allSatisfy { $0.reason == .targetMissing })
    }

    @Test func withNoSecondaryAccountTheDefaultCodexListIsLinked() async throws {
        let all = ["config.toml", "AGENTS.md", "hooks.json", "rules", "skills", "plugins", "sessions", "archived_sessions", "session_index.jsonl", "history.jsonl"]
        for name in all { machine.makeShared(".codex/" + name, folder: !name.contains(".")) }

        let plan = try #require(await sheet(.codex, "work").plan)

        #expect(plan.folder == machine.home + "/.codex-work")
        #expect(plan.links.map(\.name) == all)
        #expect(plan.links.allSatisfy { $0.destination == machine.home + "/.codex/" + $0.name })
        #expect(plan.skipped.isEmpty)
    }

    @Test func aLoginIsNeverLinkedFromTheSecondaryAccount() async throws {
        machine.makeCodexAccount(".codex-work")
        machine.makeShared(".codex/config.toml")
        machine.link(".codex-work/config.toml", to: machine.home + "/.codex/config.toml")
        machine.makeShared("elsewhere/auth.json")
        try FileManager.default.removeItem(atPath: machine.path(".codex-work/auth.json"))
        machine.link(".codex-work/auth.json", to: machine.home + "/elsewhere/auth.json")
        machine.writeJSON(Codex.auth(token: "w", refreshToken: "w-r", accountID: "a"), to: machine.home + "/elsewhere/auth.json")

        let plan = try #require(await sheet(.codex, "two").plan)

        #expect(plan.links.map(\.name) == ["config.toml"])
        #expect(plan.skipped == [SkippedLink(name: "auth.json", destination: machine.home + "/elsewhere/auth.json", reason: .login)])
    }

    // MARK: a folder that is already there

    @Test func aFolderThatIsAlreadyLoggedInIsRefused() async {
        machine.makeClaudeAccount(".claude-sub")
        machine.makeKeychainClaudeAccount(".claude-kc")
        machine.makeCodexAccount(".codex-work")

        for (provider, name) in [(Provider.claude, "sub"), (.claude, "kc"), (.codex, "work")] {
            let sheet = await sheet(provider, name)
            #expect(sheet.problem == "이미 로그인된 폴더예요", "\(name)")
            #expect(!sheet.canLogIn)
            #expect(sheet.plan == nil)
        }
    }

    @Test func aFolderWithoutALoginIsUsedAsItIsAndKeepsWhatItHolds() async throws {
        makeClaudeSub()
        machine.makeFolder(".claude-test")
        try Data("mine".utf8).write(to: URL(fileURLWithPath: machine.path(".claude-test/settings.json")))
        machine.link(".claude-test/skills", to: machine.home + "/.claude/skills")

        let plan = try #require(await sheet("test").plan)

        #expect(!plan.createsFolder)
        #expect(plan.links.map(\.name) == ["output-styles", "plugins", "projects"])
        #expect(plan.skipped.filter { $0.reason == .alreadyInFolder }.map(\.name) == ["settings.json", "skills"])
    }

    @Test func aFileWhereTheFolderWouldGoIsRefused() async throws {
        try Data().write(to: URL(fileURLWithPath: machine.path(".claude-test")))

        let sheet = await sheet("test")

        #expect(sheet.problem == "같은 이름의 파일이 있어요")
        #expect(!sheet.canLogIn)
    }

    // MARK: making it

    @Test func makingTheAccountMakesTheFolderAndEveryPlannedLinkAndNothingElse() async throws {
        makeClaudeSub()
        let plan = try #require(await sheet("test").plan)
        let maker = RecordingFolderMaker()
        let before = machine.files.writes

        try creation.make(plan, with: maker)

        let folder = machine.path(".claude-test")
        #expect(maker.log == [.folder(folder)] + plan.links.map { .link(folder + "/" + $0.name, to: $0.destination) })
        for link in plan.links {
            #expect(FileManager.default.destinationOfSymbolicLinkIfAny(folder + "/" + link.name) == link.destination)
        }
        #expect(machine.files.writes == before)
        #expect(!FileManager.default.fileExists(atPath: folder + "/.claude.json"))
    }

    @Test func makingIntoAFolderWithoutALoginLeavesItsOwnFilesAlone() async throws {
        makeClaudeSub()
        machine.makeFolder(".claude-test")
        try Data("mine".utf8).write(to: URL(fileURLWithPath: machine.path(".claude-test/settings.json")))
        let plan = try #require(await sheet("test").plan)
        let maker = RecordingFolderMaker()

        try creation.make(plan, with: maker)

        #expect(!maker.log.contains(.folder(machine.path(".claude-test"))))
        #expect(try String(contentsOfFile: machine.path(".claude-test/settings.json"), encoding: .utf8) == "mine")
        #expect(maker.log.map { if case .link(let at, _) = $0 { (at as NSString).lastPathComponent } else { "" } } == ["output-styles", "plugins", "projects", "skills"])
    }
}

extension FileManager {
    func destinationOfSymbolicLinkIfAny(_ path: String) -> String? {
        try? destinationOfSymbolicLink(atPath: path)
    }
}
