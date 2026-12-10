import Foundation
import Testing
@testable import UsageCore

/// The Menu-Bar Item for one Account (AC-11 menu-bar part, AC-12 one-account part).
@Suite struct MenuBarModelTests {
    static let t0 = FakeMachine.sampleMoment
    let machine = FakeMachine()

    init() {
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth(expiresAtMs: 4_000_000_000_000))
    }

    func refreshed(weeklyUsed: Double?) async -> Snapshot {
        var limits: [[String: Any]] = [ClaudeResponseTests.limit("weekly_scoped", 10, "2026-12-06T19:00:00Z", model: "Fable")]
        if let weeklyUsed { limits.append(ClaudeResponseTests.limit("weekly_all", weeklyUsed, "2026-12-06T19:00:00Z")) }
        machine.http.reply(to: Claude.usageURL, body: Fixture.body(["limits": limits]))
        return await UsageEngine(environment: machine.environment).refresh()
    }

    func entry(weeklyUsed: Double?, minutesLater: Double = 0) async -> MenuBarEntry? {
        let snapshot = await refreshed(weeklyUsed: weeklyUsed)
        return MenuBarModel(snapshot: snapshot, now: Self.t0.addingTimeInterval(minutesLater * 60)).items.first
    }

    @Test(arguments: [
        (50.0, UsageLevel.green), (51.0, .yellow), (75.0, .yellow), (76.0, .orange),
        (90.0, .orange), (91.0, .red), (0.0, .green), (100.0, .red),
    ])
    func theShareLeftPicksOneOfFourColours(used: Double, level: UsageLevel) async {
        #expect(await entry(weeklyUsed: used)?.tone == .level(level))
    }

    @Test(arguments: [(0.4, "99%"), (12.7, "87%"), (31.0, "69%"), (99.9, "0%"), (0.0, "100%"), (100.0, "0%"), (28.0, "72%")])
    func theShareLeftIsRoundedDown(used: Double, text: String) async {
        #expect(await entry(weeklyUsed: used)?.text == text)
    }

    @Test func anAccountWithNoWeeklyWindowShowsADash() async {
        let item = await entry(weeklyUsed: nil)

        #expect(item?.text == "–")
        #expect(item?.tone == .neutral)
    }

    @Test func aReadingSixteenMinutesOldIsGreyWithATilde() async {
        let item = await entry(weeklyUsed: 28, minutesLater: 16)

        #expect(item?.text == "~72%")
        #expect(item?.tone == .stale)
    }

    /// "Older than 15 minutes": exactly 15 is not yet stale.
    @Test func aReadingExactlyFifteenMinutesOldIsNotYetStale() async {
        let item = await entry(weeklyUsed: 28, minutesLater: 15)

        #expect(item?.text == "72%")
        #expect(item?.tone == .level(.green))
    }

    @Test func aReadingFourteenMinutesOldKeepsItsColour() async {
        let item = await entry(weeklyUsed: 28, minutesLater: 14)

        #expect(item?.text == "72%")
        #expect(item?.tone == .level(.green))
    }

    @Test(arguments: [1.0, 16.0])
    func anExpiredLoginIsGreyWithoutATildeAndSaysSoAloud(minutesLater: Double) async {
        let engine = UsageEngine(environment: machine.environment)
        machine.http.reply(to: Claude.usageURL, body: Fixture.body(["limits": [ClaudeResponseTests.limit("weekly_all", 28, "2026-12-06T19:00:00Z")]]))
        _ = await engine.refresh()
        machine.clock.set(Self.t0.addingTimeInterval(60))
        machine.http.reply(to: Claude.usageURL, .response(HTTPResponse(status: 401, body: Data())))
        let snapshot = await engine.refresh()
        let now = Self.t0.addingTimeInterval(minutesLater * 60)

        let item = MenuBarModel(snapshot: snapshot, now: now).items.first

        #expect(item?.text == "72%")
        #expect(item?.tone == .stale)
        #expect(MenuBarAccessibility.label(snapshot: snapshot, now: now).hasSuffix("claude 주간 72% 남음" + (minutesLater > 15 ? " 16분 전 값" : "") + " 로그인 만료"))
    }

    @Test func theItemNamesItsProviderAndHasNoBadgeForTheDefaultAccount() async {
        let item = await entry(weeklyUsed: 28)

        #expect(item?.provider == .claude)
        #expect(item?.badge == nil)
    }

    @Test func withNoAccountTheAppIconStandsAlone() async {
        let empty = FakeMachine()

        let model = MenuBarModel(snapshot: await UsageEngine(environment: empty.environment).refresh(), now: Self.t0)

        #expect(model.items.isEmpty)
        #expect(model.showsAppIcon)
    }

    @Test func withAnAccountTheAppIconIsNotShown() async {
        let model = MenuBarModel(snapshot: await refreshed(weeklyUsed: 28), now: Self.t0)

        #expect(!model.showsAppIcon)
    }
}

/// The account states the warning lines are built from (AC-11 state decision).
@Suite struct AccountHealthTests {
    static let t0 = FakeMachine.sampleMoment
    let machine = FakeMachine()

    init() {
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth(expiresAtMs: 4_000_000_000_000))
    }

    func refresh(_ engine: UsageEngine, _ reply: FakeHTTP.Reply, minutesLater: Double = 0) async -> AccountSnapshot? {
        machine.clock.set(Self.t0.addingTimeInterval(minutesLater * 60))
        machine.http.reply(to: Claude.usageURL, reply)
        return await engine.refresh().accounts.first
    }

    var good: FakeHTTP.Reply { .response(HTTPResponse(status: 200, body: Fixture.capturedBody("claude-usage-1.json"))) }

    @Test func beforeTheFirstReadingTheAccountIsLoading() async {
        let account = await UsageEngine(environment: machine.environment).restore().accounts.first

        #expect(account?.health(at: Self.t0) == .loading)
    }

    @Test func aFreshReadingIsNormal() async {
        let account = await refresh(UsageEngine(environment: machine.environment), good)

        #expect(account?.health(at: Self.t0) == .normal)
    }

    @Test func aReadingNobodyCouldReplaceForSixteenMinutesIsStale() async {
        let account = await refresh(UsageEngine(environment: machine.environment), good)

        #expect(account?.health(at: Self.t0.addingTimeInterval(16 * 60)) == .stale)
        #expect(account?.health(at: Self.t0.addingTimeInterval(14 * 60)) == .normal)
    }

    @Test func aConnectionFailureShowsOnlyOnceTheReadingIsStale() async {
        let engine = UsageEngine(environment: machine.environment)
        _ = await refresh(engine, good)

        let failed = await refresh(engine, .error(.unreachable("offline")), minutesLater: 5)

        #expect(failed?.health(at: Self.t0.addingTimeInterval(5 * 60)) == .normal)
        #expect(failed?.health(at: Self.t0.addingTimeInterval(16 * 60)) == .connectionFailed)
    }

    @Test func anUnreadableAnswerShowsOnlyOnceTheReadingIsStale() async {
        let engine = UsageEngine(environment: machine.environment)
        _ = await refresh(engine, good)

        let failed = await refresh(engine, .response(HTTPResponse(status: 200, body: Data("{}".utf8))), minutesLater: 5)

        #expect(failed?.health(at: Self.t0.addingTimeInterval(5 * 60)) == .normal)
        #expect(failed?.health(at: Self.t0.addingTimeInterval(16 * 60)) == .unreadableResponse)
    }

    @Test func aRejectedLoginShowsAtOnceEvenOnAFreshReading() async {
        let engine = UsageEngine(environment: machine.environment)
        _ = await refresh(engine, good)

        let failed = await refresh(engine, .response(HTTPResponse(status: 401, body: Data())), minutesLater: 1)

        #expect(failed?.health(at: Self.t0.addingTimeInterval(60)) == .loginExpired)
    }

    @Test func anExpiredLoginWithNoReadingAtAllIsLoginExpired() async {
        machine.keychainCredential(Claude.oauth(expiresAtMs: 1_000))

        let account = await refresh(UsageEngine(environment: machine.environment), good)

        #expect(account?.health(at: Self.t0) == .loginExpired)
    }

    @Test func aTimedOutRequestFailsAsAConnectionFailure() async {
        let account = await refresh(UsageEngine(environment: machine.environment), .error(.timedOut))

        #expect(account?.problem == .connectionFailed)
        #expect(machine.http.requests.map(\.timeout) == [15])
    }
}
