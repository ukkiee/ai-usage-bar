import Foundation
import Testing
@testable import UsageCore

private final class BlockOneKeychainRead: KeychainReader, @unchecked Sendable {
    let base: FakeKeychain
    let service: String
    let armed = Box<Bool>()
    init(_ base: FakeKeychain, _ service: String) { self.base = base; self.service = service }
    func readGenericPassword(service: String) async -> KeychainRead {
        let answer = await base.readGenericPassword(service: service)
        if service == self.service && armed.value == true {
            armed.set(false)
            return .blocked
        }
        return answer
    }
}

/// Showing a Hidden Account again runs the same refresh as the button and ⌘R
/// (spec 4.2, AC-4): discovery first, so every shown Account is read on the
/// login its folder holds at that moment, judged for copies and lost
/// rotations (AC-6, AC-7). A Codex list kept for 15 minutes is used again only
/// for the owner that read it (spec 4.15, AC-39).
@Suite(.serialized, .timeLimit(.minutes(1))) struct ShownAgainRefreshTests {
    let state = EngineStateTests()
    var m: FakeMachine { state.machine }

    func sent(refreshToken token: String) -> Int {
        m.http.requests.filter { request in
            guard request.method == "POST", request.url.absoluteString == EngineStateTests.tokenURL, let body = request.body else { return false }
            return String(decoding: body, as: UTF8.self).contains("refresh_token=" + token)
        }.count
    }

    func listReads(bearer token: String) -> Int {
        m.requests(to: Credits.codexList).filter { $0.headers["Authorization"] == "Bearer " + token }.count
    }

    // MARK: R11-1: the login the CLI wrote while the Account was hidden

    @Test func aCodexAccountShownAgainReadsTheLoginTheCLIRotatedWhileItWasHidden() async throws {
        let old = Codex.jwt(exp: state.now + 60, tag: "previous")
        let new = Codex.jwt(exp: state.now + 3600, tag: "current")
        m.makeCodexAccount(".codex", token: old, refreshToken: "spent")
        try state.hide(".codex")
        m.http.reply(to: EngineStateTests.tokenURL, status: 400, body: Data())
        m.http.reply(to: Codex.usageURL, bearer: old, status: 401, body: Data())
        m.http.reply(to: Codex.usageURL, bearer: new, body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        #expect(m.http.requests.isEmpty)

        m.makeCodexAccount(".codex", token: new, refreshToken: "current")
        try state.hide(".codex", false)
        let shown = await engine.settingsChanged()

        #expect(sent(refreshToken: "spent") == 0)
        #expect(state.requests(to: EngineStateTests.tokenURL) == 0)
        #expect(state.requests(bearer: old) == 0)
        #expect(state.limitReads(bearer: new) == 1)
        #expect(m.terminal.requests.isEmpty)
        #expect(state.account(shown, ".codex")?.problem == nil)
    }

    @Test func aClaudeAccountShownAgainReadsTheLoginTheCLIRenewedWhileItWasHidden() async throws {
        state.installClaude()
        m.makeClaudeAccount(".claude", token: "previous", expiresAtMs: (state.now + 3600) * 1000)
        try state.hide(".claude")
        m.http.reply(to: Claude.usageURL, bearer: "previous", status: 401, body: Data())
        m.http.reply(to: Claude.usageURL, bearer: "current", body: Fixture.capturedBody("claude-usage-1.json"))
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()
        #expect(m.terminal.requests.isEmpty)

        m.makeClaudeAccount(".claude", token: "current")
        try state.hide(".claude", false)
        let shown = await engine.settingsChanged()

        #expect(state.requests(bearer: "previous") == 0)
        #expect(m.terminal.requests.isEmpty)
        #expect(state.requests(bearer: "current") == 1)
        #expect(state.account(shown, ".claude")?.problem == nil)
    }

    /// The refresh reads every shown Account, not only the one shown again.
    @Test func showingAnAccountAgainRefreshesEveryShownAccount() async throws {
        m.makeCodexAccount(".codex", token: "shown")
        m.makeCodexAccount(".codex-b", token: "hidden")
        try state.hide(".codex-b")
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: m.environment)
        let before = await engine.refresh()
        #expect(state.limitReads(bearer: "shown") == 1)

        try state.hide(".codex-b", false)
        let after = await engine.settingsChanged()

        #expect(state.limitReads(bearer: "shown") == 2)
        #expect(state.limitReads(bearer: "hidden") == 1)
        #expect(after.lastRefreshAt != nil)
        #expect(after.lastRefreshAt != before.lastRefreshAt || m.clock.now() == before.lastRefreshAt)
    }

    /// Shown again while a refresh runs: that refresh ends, then one more runs.
    @Test func anAccountShownAgainDuringARefreshIsReadByOneMoreRefreshAfterIt() async throws {
        let old = Codex.jwt(exp: state.now + 3600, tag: "old")
        let new = Codex.jwt(exp: state.now + 3600, tag: "new")
        m.makeCodexAccount(".codex", token: "shown")
        m.makeCodexAccount(".codex-b", token: old)
        try state.hide(".codex-b")
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let machine = m
        m.http.onSend { request in
            if request.headers["Authorization"] == "Bearer shown" { machine.http.holdReplies() }
        }
        let engine = UsageEngine(environment: m.environment)
        let refresh = Task { await engine.refresh() }
        try await m.waitUntil("the shown Account's read is out") { m.http.heldCount == 1 }
        m.http.onSend { _ in }
        m.makeCodexAccount(".codex-b", token: new)
        try state.hide(".codex-b", false)
        _ = await engine.settingsChanged()
        #expect(state.requests(bearer: new) == 0)
        m.http.releaseReplies()
        _ = try await m.finish(refresh, "the refresh and the one after it")

        #expect(state.requests(bearer: old) == 0)
        #expect(state.limitReads(bearer: new) == 1)
        #expect(state.limitReads(bearer: "shown") == 2)
    }

    // MARK: R12-2: shown during the discovery of another Account shown again

    @Test(.holdsAThread) func anAccountShownDuringTheDiscoveryOfAnotherIsReadOnItsNewLogin() async throws {
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        m.http.reply(to: EngineStateTests.tokenURL, status: 400, body: Data())
        let old = Codex.jwt(exp: state.now + 60, tag: "old")
        let new = Codex.jwt(exp: state.now + 3600, tag: "new")
        m.makeCodexAccount(".codex", token: old, refreshToken: "used")
        m.makeCodexAccount(".codex-z", token: "other")
        try state.hide(".codex")
        try state.hide(".codex-z")
        let engine = UsageEngine(environment: m.environment)
        _ = await engine.refresh()
        let paused = Box<Bool>()
        let resume = DispatchSemaphore(value: 0)
        let machine = m
        m.files.beforeRead { path in
            guard path == machine.path(".codex-z/auth.json"), paused.value == nil else { return }
            paused.set(true)
            HoldsAThread.check()
            _ = resume.wait(timeout: .now() + 5)
        }
        try state.hide(".codex-z", false)
        let first = Task { await engine.settingsChanged() }
        try await m.waitUntil("the earlier home has been read") { paused.value == true }
        m.makeCodexAccount(".codex", token: new, refreshToken: "current")
        try state.hide(".codex", false)
        _ = await engine.settingsChanged()
        resume.signal()
        _ = try await m.finish(first, "both accounts shown")

        #expect(m.requests(to: EngineStateTests.tokenURL).count == 0)
        #expect(state.requests(bearer: old) == 0)
        #expect(state.limitReads(bearer: new) == 1)
    }

    // MARK: R12-1: a spent token another home still holds

    @Test func aHiddenHomeDoesNotReleaseAnotherHomesSpentToken() async throws {
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        m.http.reply(to: EngineStateTests.tokenURL, status: 400, body: Data())
        let old = Codex.jwt(exp: state.now + 60, tag: "old")
        let new = Codex.jwt(exp: state.now + 3600, tag: "new")
        m.makeCodexAccount(".codex", token: old, refreshToken: "used")
        try state.hide(".codex")
        RotationLoss(environment: m.environment).record(home: m.path(".codex"), spent: "used", received: "unsaved")
        m.makeCodexAccount(".codex-b", token: old, refreshToken: "used")
        m.makeCodexAccount(".codex", token: new, refreshToken: "current")
        let engine = UsageEngine(environment: m.environment)
        _ = await engine.restore()
        _ = await engine.refresh()

        #expect(sent(refreshToken: "used") == 0)
    }

    @Test func aRestoreThatRenewsNothingKeepsASpentTokenForTheNextRun() async throws {
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        m.http.reply(to: EngineStateTests.tokenURL, status: 400, body: Data())
        let old = Codex.jwt(exp: state.now + 60, tag: "old")
        let new = Codex.jwt(exp: state.now + 3600, tag: "new")
        m.makeCodexAccount(".codex", token: old, refreshToken: "used")
        RotationLoss(environment: m.environment).record(home: m.path(".codex"), spent: "used", received: "unsaved")
        m.makeCodexAccount(".codex-b", token: old, refreshToken: "used")
        m.makeCodexAccount(".codex", token: new, refreshToken: "current")
        _ = await UsageEngine(environment: m.environment, renewsLogins: false).restore()
        #expect(m.http.requests.isEmpty)
        try FileManager.default.moveItem(atPath: m.path(".codex"), toPath: m.root + "/codex-away")

        let engine = UsageEngine(environment: m.environment)
        _ = await engine.restore()
        _ = await engine.refresh()

        #expect(sent(refreshToken: "used") == 0)
    }

    // MARK: R12-3: a round whose Keychain read was refused

    @Test func aRoundWithARefusedKeychainKeepsTheCopyFingerprint() async throws {
        m.makeKeychainClaudeAccount(".claude", refreshToken: "copy")
        m.makeKeychainClaudeAccount(".claude-b", refreshToken: "copy")
        m.makeCodexAccount(".codex")
        m.makeCodexAccount(".codex-b")
        try state.hide(".codex-b")
        let backupService = ClaudeKeychainService.name(home: m.path(".claude-b"), homeDirectory: m.home)
        m.keychainCredential(Claude.oauth(token: "backup", refreshToken: "copy", expiresAtMs: (state.now - 60) * 1000), service: backupService)
        m.installClaude()
        m.terminal.play.quits = true
        let keychain = BlockOneKeychainRead(m.keychain, ClaudeKeychainService.base)
        var environment = m.environment
        environment.keychain = keychain
        let engine = UsageEngine(environment: environment)
        _ = await engine.restore()
        let record = m.state + "/login-copies.json"
        let fingerprint = LoginCopies.fingerprint("copy")
        func remembers() throws -> Bool {
            try String(contentsOfFile: record, encoding: .utf8).contains(fingerprint)
        }
        #expect(try remembers())
        m.makeKeychainClaudeAccount(".claude", refreshToken: "one")
        let away = m.root + "/detached"
        try FileManager.default.moveItem(atPath: m.path(".claude-b"), toPath: away)
        try state.hide(".codex-b", false)
        keychain.armed.set(true)
        _ = await engine.settingsChanged()
        #expect(keychain.armed.value == false)
        #expect(try remembers())

        try FileManager.default.moveItem(atPath: away, toPath: m.path(".claude-b"))
        let next = await engine.rediscover(reading: m.path(".claude-b"))
        #expect(state.account(next, ".claude-b")?.isCopy == true)
        #expect(m.terminal.requests.count == 0)
    }

    // MARK: R12-4: a rotation lost by this very refresh

    @Test func aRotationLostInARefreshStaysLostWhenTheAccountIsShownAgain() async throws {
        let old = Codex.jwt(exp: state.now + 60, tag: "old")
        m.makeCodexAccount(".codex", token: old, refreshToken: "used")
        m.makeClaudeAccount(".claude")
        m.installClaude()
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        m.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        m.http.reply(to: Credits.claudeGrants, body: Fixture.capturedBody("claude-reset-grants.json"))
        m.http.reply(to: EngineStateTests.tokenURL, body: Fixture.body(["access_token": "replacement", "refresh_token": "replacement-refresh"]))
        let machine = m
        m.http.onSend { request in
            if request.url.absoluteString == Credits.claudeGrants { machine.http.holdReplies() }
        }
        m.setPermissions(0o555, m.path(".codex"))
        defer { m.setPermissions(0o755, m.path(".codex")) }
        let engine = UsageEngine(environment: m.environment)
        let refresh = Task { await engine.refresh() }
        try await m.waitUntil("the grant read after the loss") { m.http.heldCount == 1 }
        #expect(state.requests(bearer: old) == 0)
        #expect(m.log.text.contains("token rotated but NOT saved"))
        _ = try await state.hideAndShowAgain(".codex", on: engine)
        m.http.onSend { _ in }
        m.http.releaseReplies()
        let result = try await m.finish(refresh, "the refresh and the one after it")

        #expect(m.requests(to: EngineStateTests.tokenURL).count == 1)
        #expect(state.requests(bearer: old) == 0)
        #expect(state.account(result, ".codex")?.problem == .loginExpired)
    }

    @Test func aCodexAccountShownAgainWithALostRotationSendsNothing() async throws {
        let token = Codex.jwt(exp: state.now + 3600, tag: "held")
        m.makeCodexAccount(".codex", token: token, refreshToken: "spent")
        RotationLoss(environment: m.environment).record(home: m.path(".codex"), spent: "spent", received: "never-saved")
        try state.hide(".codex")
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        let engine = UsageEngine(environment: m.environment)
        await engine.refresh()

        try state.hide(".codex", false)
        let shown = await engine.settingsChanged()

        #expect(state.requests(to: EngineStateTests.tokenURL) == 0)
        #expect(state.requests(bearer: token) == 0)
        #expect(state.account(shown, ".codex")?.problem == .loginExpired)
    }

    // MARK: R12-5: a kept list belongs to the owner that read it

    @Test func aListKeptForAnotherOwnerIsDroppedAndReadForTheNewOne() async throws {
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        m.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
        m.makeCodexAccount(".codex", token: "before", accountID: "first")
        let engine = UsageEngine(environment: m.environment)
        _ = await engine.refresh()
        let first = await engine.loadResetCredits(m.path(".codex"))
        #expect(state.account(first, ".codex")?.resetCreditList.items?.count == 2)
        m.clock.advance(by: 1)
        m.makeCodexAccount(".codex", token: "after", accountID: "second")
        m.http.reply(to: Credits.codexList, bearer: "after", body: Credits.json(#"{"credits":[]}"#))
        _ = await engine.refresh()

        let next = await engine.loadResetCredits(m.path(".codex"))

        #expect(listReads(bearer: "after") == 1)
        #expect(state.account(next, ".codex")?.resetCreditList.items?.count == 0)
    }

    @Test func aListKeptForTheSameOwnerIsUsedAgainAfterItsTokenRotated() async throws {
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        m.http.reply(to: Credits.codexList, body: Fixture.capturedBody("codex-reset-credits.json"))
        m.makeCodexAccount(".codex", token: "before", accountID: "first")
        let engine = UsageEngine(environment: m.environment)
        _ = await engine.refresh()
        _ = await engine.loadResetCredits(m.path(".codex"))
        m.clock.advance(by: 1)
        m.makeCodexAccount(".codex", token: "after", accountID: "first")
        _ = await engine.refresh()

        let next = await engine.loadResetCredits(m.path(".codex"))

        #expect(m.requests(to: Credits.codexList).count == 1)
        #expect(state.account(next, ".codex")?.resetCreditList.items?.count == 2)
    }

    // MARK: R12-6: one list read for a list opened twice while it waits

    @Test(.holdsAThread) func aListOpenedAgainWhileItLoadsIsReadOnce() async throws {
        m.makeCodexAccount(".codex", token: "old", accountID: "old-owner")
        m.makeClaudeAccount(".claude")
        m.installClaude()
        m.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        m.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        m.http.reply(to: Credits.claudeGrants, body: Fixture.capturedBody("claude-reset-grants.json"))
        let engine = UsageEngine(environment: m.environment)
        // The first refresh reads the list too (reset-highlight spec 4.4);
        // only the reads after it wait.
        _ = await engine.refresh()
        let oldReadsBefore = listReads(bearer: "old")
        m.http.reply(to: Credits.codexList, .stall(m.clock))
        let gate = Box<Bool>()
        let resume = DispatchSemaphore(value: 0)
        let machine = m
        m.files.beforeRead { path in
            if path == machine.path(".codex/auth.json") && gate.value == nil {
                gate.set(true)
                HoldsAThread.check()
                _ = resume.wait(timeout: .now() + 5)
            }
        }
        m.http.onSend { request in
            if request.url.absoluteString == Credits.claudeGrants { machine.http.holdReplies() }
        }
        m.clock.advance(by: 3600)
        m.makeCodexAccount(".codex", token: "new", accountID: "new-owner")
        let refresh = Task { await engine.refresh() }
        try await m.waitUntil("discovery started") { gate.value == true }
        let opening = Task { await engine.loadResetCredits(m.path(".codex")) }
        for _ in 0..<1000 {
            if state.account(await engine.snapshot, ".codex")?.resetCreditList.isLoading == true { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        resume.signal()
        try await m.waitUntil("new counts, pending grant") { m.http.heldCount == 1 }
        let reopened = Task { await engine.loadResetCredits(m.path(".codex")) }
        for _ in 0..<100 {
            if state.account(await engine.snapshot, ".codex")?.resetCreditList.isLoading == true { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        m.http.onSend { _ in }
        m.http.releaseReplies()
        _ = try await m.finish(refresh, "refresh ended")
        try await m.waitUntil("one or more list requests") { m.clock.sleeperCount > 0 }
        for _ in 0..<100 where m.clock.sleeperCount < 2 { try await Task.sleep(nanoseconds: 1_000_000) }
        m.clock.advance(by: 15)
        _ = try await m.finish(opening, "first list ended")
        _ = try await m.finish(reopened, "reopened list ended")
        // The first opening goes out on the login the latest refresh had
        // found (spec 4.15); each login is asked once.
        #expect(listReads(bearer: "old") - oldReadsBefore <= 1)
        #expect(listReads(bearer: "new") == 1)
    }
}
