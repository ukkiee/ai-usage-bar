import Foundation
import Testing
@testable import UsageCore

/// After a CLI login (spec 4.10, AC-28, AC-30): a new Account joins the end of
/// its Provider's group, and "다시 로그인" reads only the Account logged into.
@Suite(.timeLimit(.minutes(1))) struct ReloginTests {
    let machine = FakeMachine()
    let terminal: FakeLoginTerminal

    init() {
        terminal = FakeLoginTerminal(clock: machine.clock)
        machine.makeClaudeAccount(".claude", token: "main")
        // Expired, with no `claude` to refresh it: a login only a person can renew.
        machine.makeClaudeAccount(".claude-sub", token: "sub", expiresAtMs: 1_000)
        machine.makeCodexAccount(".codex", token: "cx")
        machine.http.reply(to: Claude.usageURL, bearer: "main", body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Claude.usageURL, bearer: "renewed", body: MultiAccountTests.claudeWeekly(77))
        machine.http.reply(to: Codex.usageURL, bearer: "cx", body: Fixture.capturedBody("codex-usage-1.json"))
    }

    /// The machine as the login sees it: `claude` installed, the fake CLI on
    /// its terminal. The engine's own environment has no `claude`.
    var login: CLILogin {
        machine.installCommand("claude", in: "/opt/homebrew/bin")
        var environment = machine.environment
        environment.terminals = terminal
        return CLILogin(environment: environment)
    }

    func renews(_ folder: String) {
        let machine = machine
        terminal.login = { _ in
            machine.makeClaudeAccount(folder, token: "renewed")
        }
    }

    /// Up to two seconds of real time, then the test fails rather than hangs.
    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(nanoseconds: 1_000_000) }
        try #require(condition())
    }

    func requests(bearer token: String) -> Int {
        machine.http.requests.filter { $0.headers["Authorization"] == "Bearer " + token }.count
    }

    @Test func anExpiredLoginOffersReloginInThePanelAndTheSettings() async {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        let panel = PanelModel(snapshot: snapshot, now: FakeMachine.sampleMoment, timeZone: machine.environment.timeZone)
        #expect(panel.accounts.map { $0.warning?.relogin } == [nil, "다시 로그인", nil])
        #expect(panel.accounts[1].warning?.reloginName == "claude-sub 다시 로그인")
        let settings = SettingsModel(snapshot: snapshot, settings: AppSettings(), launchAtLogin: true, version: "", homeDirectory: machine.home, now: .now)
        #expect(settings.accounts.map(\.offersRelogin) == [false, true, false])
        #expect(SettingsAccountRow.reloginTitle == "다시 로그인")
    }

    @Test func theReloginSheetNamesTheAccountAndItsFolder() async throws {
        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        let sheet = AddAccountSheet.relogin(snapshot.accounts[1], homeDirectory: machine.home, commandFound: true)
        let missing = AddAccountSheet.relogin(snapshot.accounts[1], homeDirectory: machine.home, commandFound: false)

        #expect(sheet.title == "claude-sub 다시 로그인")
        #expect(sheet.isRelogin)
        #expect(sheet.folderText == "폴더: ~/.claude-sub")
        #expect(sheet.phase == .running)
        #expect(missing.problem == "claude 명령을 찾지 못했어요")
        #expect(!missing.canLogIn)
        #expect(missing.phase == .editing)
    }

    @Test func aConnectionThatFailedOffersNoRelogin() async {
        machine.http.reply(to: Codex.usageURL, bearer: "cx", .error(.unreachable("offline")))
        var snapshot = await UsageEngine(environment: machine.environment).refresh()
        snapshot.accounts[2].reading = UsageReading(provider: .codex, plan: "Pro", windows: [], capturedAt: FakeMachine.sampleMoment.addingTimeInterval(-3600))

        let panel = PanelModel(snapshot: snapshot, now: FakeMachine.sampleMoment, timeZone: machine.environment.timeZone)

        #expect(panel.accounts[2].warning?.kind == .connectionFailed)
        #expect(panel.accounts[2].warning?.relogin == nil)
    }

    @Test func reloggingInReadsThatAccountAtOnceAndNoOther() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        renews(".claude-sub")
        let before = machine.http.requestCount

        let outcome = await login.run(.claude, home: machine.path(".claude-sub"))
        let snapshot = await engine.rediscover(reading: machine.path(".claude-sub"))

        #expect(outcome == .loggedIn)
        #expect(terminal.requests.first?.environment["CLAUDE_CONFIG_DIR"] == machine.path(".claude-sub"))
        #expect(requests(bearer: "renewed") == 1)
        #expect(machine.http.requestCount == before + 1)
        #expect(snapshot.accounts[1].problem == nil)
        #expect(MenuBarModel(snapshot: snapshot, now: FakeMachine.sampleMoment).items.map(\.text) == ["69%", "23%", "0%"])
    }

    @Test func aNewAccountJoinsTheEndOfItsGroupWithItsBadge() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let first = await engine.refresh()
        let creation = AccountCreation(environment: machine.environment)
        let plan = try #require(await creation.sheet(provider: .claude, name: "test", accounts: first.accounts).plan)
        try creation.make(plan, with: RecordingFolderMaker())
        renews(".claude-test")
        let before = machine.http.requestCount

        let outcome = await login.run(.claude, home: plan.folder)
        let snapshot = await engine.rediscover(reading: plan.folder)

        #expect(outcome == .loggedIn)
        try #require(snapshot.accounts.map(\.name) == ["claude", "claude-sub", "claude-test", "codex"])
        #expect(snapshot.accounts[2].badge == "T")
        #expect(snapshot.accounts[2].reading != nil)
        #expect(machine.http.requestCount == before + 1)
    }

    @Test func aFailedLoginLeavesTheNewFolderAndAddsNoAccount() async throws {
        let engine = UsageEngine(environment: machine.environment)
        let first = await engine.refresh()
        let creation = AccountCreation(environment: machine.environment)
        let plan = try #require(await creation.sheet(provider: .claude, name: "test", accounts: first.accounts).plan)
        try creation.make(plan, with: RecordingFolderMaker())
        terminal.exitCode = 1

        let outcome = await login.run(.claude, home: plan.folder)
        let snapshot = await engine.rediscover()

        #expect(outcome == .failed("로그인하지 못했어요 (종료 코드 1)"))
        #expect(FileManager.default.fileExists(atPath: plan.folder))
        #expect(snapshot.accounts.map(\.name) == ["claude", "claude-sub", "codex"])
    }

    @Test func aLoginThatEndsDuringARefreshIsReadOnceThatRefreshIsDone() async throws {
        let engine = UsageEngine(environment: machine.environment)
        await engine.refresh()
        machine.http.holdReplies()
        let running = Task { await engine.refresh() }
        try await waitUntil { machine.http.heldCount >= 2 }
        renews(".claude-sub")
        #expect(await login.run(.claude, home: machine.path(".claude-sub")) == .loggedIn)

        let reading = Task { await engine.rediscover(reading: machine.path(".claude-sub")) }
        try await Task.sleep(nanoseconds: 20_000_000)
        // The read waits for the refresh to end: without that wait its request
        // would already be out (and held).
        let renewedWhileRefreshing = requests(bearer: "renewed")
        machine.http.releaseReplies()
        _ = await running.value
        let snapshot = try await machine.finish(reading, "the read once the refresh is done")

        #expect(renewedWhileRefreshing == 0)

        #expect(snapshot.accounts[1].problem == nil)
        #expect(snapshot.accounts[1].reading?.windows.isEmpty == false)
        #expect(requests(bearer: "renewed") == 1)
    }
}
