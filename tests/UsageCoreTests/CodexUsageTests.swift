import Foundation
import Testing
@testable import UsageCore

/// Codex's usage answer and request (AC-9).
@Suite struct CodexUsageTests {
    static let t0 = FakeMachine.sampleMoment                  // 2026-12-01T09:14:03Z
    static let hour: Double = 3600
    static let day: Double = 86_400
    let machine = FakeMachine()

    init() {
        machine.makeCodexAccount(".codex", token: "tok", accountID: "acct-1")
    }

    static func window(used: Any? = 13, seconds: Any? = 604_800, resetAt: Any? = t0.timeIntervalSince1970 + 5 * day) -> [String: Any] {
        var window: [String: Any] = [:]
        if let used { window["used_percent"] = used }
        if let seconds { window["limit_window_seconds"] = seconds }
        if let resetAt { window["reset_at"] = resetAt }
        return window
    }

    static func answer(primary: [String: Any]? = window(), secondary: [String: Any]? = nil, plan: String? = "prolite", extra: [String: Any] = [:]) -> [String: Any] {
        var body: [String: Any] = ["rate_limit": ["primary_window": primary.map { $0 as Any } ?? NSNull(), "secondary_window": secondary.map { $0 as Any } ?? NSNull()]]
        if let plan { body["plan_type"] = plan }
        body.merge(extra) { _, new in new }
        return body
    }

    @discardableResult
    func refresh(_ body: [String: Any], engine: UsageEngine? = nil) async -> AccountSnapshot? {
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(body))
        return await (engine ?? UsageEngine(environment: machine.environment)).refresh().accounts.first
    }

    func reading(_ body: [String: Any]) async -> UsageReading? { await refresh(body)?.reading }

    // MARK: The measured answer

    @Test func theMeasuredSampleIsOneWeeklyWindowWithNothingLeftOnPro100WithOneCredit() async {
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))

        let snapshot = await UsageEngine(environment: machine.environment).refresh()
        let account = snapshot.accounts.first

        #expect(account?.reading?.windows.map(\.id) == ["weekly"])
        #expect(account?.reading?.window("weekly").map { PercentFormat.left(used: $0.used) } == 0)
        #expect(account?.reading?.window("weekly")?.resetsAt == Date(timeIntervalSince1970: 1_796_188_392))
        #expect(account?.reading?.plan == "Pro 100")
        #expect(account?.resetCredits == 1)
        #expect(account?.email == "<str 17>")
        #expect(account?.problem == nil)
        #expect(MenuBarModel(snapshot: snapshot, now: Self.t0).items.map(\.text) == ["0%"])
    }

    @Test func theUsageRequestCarriesTheTokenAndTheAccountID() async {
        await refresh(Self.answer())

        let request = machine.http.requests.first
        #expect(request?.method == "GET")
        #expect(request?.url.absoluteString == "https://chatgpt.com/backend-api/wham/usage")
        #expect(request?.headers == ["Authorization": "Bearer tok", "ChatGPT-Account-Id": "acct-1"])
        #expect(request?.timeout == 15)
    }

    @Test func withNoAccountIDTheHeaderIsLeftOut() async {
        machine.writeJSON(Codex.auth(token: "tok", refreshToken: "r", accountID: nil), to: machine.path(".codex/auth.json"))

        await refresh(Self.answer())

        #expect(machine.http.requests.first?.headers == ["Authorization": "Bearer tok"])
    }

    // MARK: Windows

    @Test func aWindowIsKnownByItsLengthNotByWhichSlotItCameIn() async {
        let reading = await reading(Self.answer(
            primary: Self.window(used: 47, seconds: 18_000, resetAt: Self.t0.timeIntervalSince1970 + 2 * Self.hour),
            secondary: Self.window(used: 13)
        ))

        #expect(reading?.windows.map(\.id) == ["session", "weekly"])
        #expect(reading?.windows.map(\.used) == [47, 13])
        #expect(reading?.windows.map(\.label) == ["", ""])
    }

    @Test(arguments: [(172_800, "2일"), (432_000, "5일"), (10_800, "3시간"), (90_000, "25시간"), (1_200, "20분")])
    func aWindowOfAnotherLengthIsNamedByItsLength(seconds: Int, label: String) async {
        let reading = await reading(Self.answer(primary: Self.window(seconds: seconds)))

        #expect(reading?.windows.map(\.id) == ["window_length:\(seconds)"])
        #expect(reading?.windows.first?.label == label)
    }

    @Test func twoWindowsOfOtherLengthsKeepTheirOwnIDsSharesAndResets() async {
        let reading = await reading(Self.answer(
            primary: Self.window(used: 30, seconds: 172_800, resetAt: Self.t0.timeIntervalSince1970 + Self.day),
            secondary: Self.window(used: 60, seconds: 432_000, resetAt: Self.t0.timeIntervalSince1970 + 4 * Self.day)
        ))

        #expect(reading?.windows.map(\.id) == ["window_length:172800", "window_length:432000"])
        #expect(reading?.windows.map(\.label) == ["2일", "5일"])
        #expect(reading?.windows.map(\.used) == [30, 60])
        #expect(reading?.windows.map(\.resetsAt) == [Self.t0.addingTimeInterval(Self.day), Self.t0.addingTimeInterval(4 * Self.day)])
    }

    @Test func aNullWindowIsNoWindow() async {
        let reading = await reading(Self.answer(primary: Self.window(), secondary: nil))

        #expect(reading?.windows.map(\.id) == ["weekly"])
    }

    @Test func aWindowWithNoLengthOrNoShareIsLeftOut() async {
        let reading = await reading(Self.answer(primary: Self.window(seconds: nil), secondary: Self.window(used: nil, seconds: 18_000)))
        #expect(reading == nil)

        let kept = await self.reading(Self.answer(primary: Self.window(seconds: nil), secondary: Self.window(seconds: 604_800)))
        #expect(kept?.windows.map(\.id) == ["weekly"])
    }

    @Test func aShareAboveOneHundredIsClampedAndLogged() async {
        let reading = await reading(Self.answer(primary: Self.window(used: 130)))

        #expect(reading?.window("weekly")?.used == 100)
        #expect(machine.log.text.contains("clamped"))
    }

    // MARK: Plan, credits, email

    @Test func theReadingRecordsItsProviderItsPlanAndWhenItWasTaken() async {
        let reading = await reading(Self.answer())

        #expect(reading?.provider == .codex)
        #expect(reading?.plan == "Pro 100")
        #expect(reading?.capturedAt == Self.t0)
    }

    @Test(arguments: [
        ("free", "Free"), ("plus", "Plus"), ("pro", "Pro 200"), ("prolite", "Pro 100"), ("team", "Team"),
        ("business", "Business"), ("enterprise", "Enterprise"), ("edu", "Edu"), ("PRO", "Pro 200"),
    ])
    func thePlanIsNamedFromItsType(type: String, plan: String) async {
        #expect(await reading(Self.answer(plan: type))?.plan == plan)
    }

    @Test func withNoPlanTypeThePlanIsBlank() async {
        #expect(await reading(Self.answer(plan: nil))?.plan == "")
    }

    @Test func zeroCreditsLeftIsZeroAndNoCreditFieldIsNone() async {
        let zero = await refresh(Self.answer(extra: ["rate_limit_reset_credits": ["available_count": 0]]))
        #expect(zero?.resetCredits == 0)

        let none = await refresh(Self.answer())
        #expect(none?.resetCredits == nil)
    }

    @Test func theEmailComesFromTheAnswer() async {
        #expect(await refresh(Self.answer(extra: ["email": "me@example.com"]))?.email == "me@example.com")
    }

    // MARK: Resets

    @Test(arguments: ["milliseconds", "relative", "text"])
    func anImplausibleResetIsDroppedButTheWindowStays(kind: String) async {
        let resetAt: Any = switch kind {
        case "milliseconds": (Self.t0.timeIntervalSince1970 + Self.hour) * 1000
        case "relative": 477_230                       // reset_after_seconds taken as a moment
        default: "soon"
        }
        let reading = await reading(Self.answer(primary: Self.window(used: 47, resetAt: resetAt)))

        #expect(reading?.window("weekly")?.used == 47)
        #expect(reading?.window("weekly")?.resetsAt == nil)
    }

    @Test func aResetThatFailsCheckingKeepsTheOneAlreadyKnown() async {
        let engine = UsageEngine(environment: machine.environment)
        let known = Self.t0.timeIntervalSince1970 + 2 * Self.hour
        await refresh(Self.answer(primary: Self.window(seconds: 18_000, resetAt: known)), engine: engine)

        let second = await refresh(Self.answer(primary: Self.window(seconds: 18_000, resetAt: "whenever")), engine: engine)

        #expect(second?.reading?.window("session")?.resetsAt == Date(timeIntervalSince1970: known))
    }

    // MARK: Failures

    @Test func anAnswerWithNoWindowsKeepsThePreviousReading() async {
        let engine = UsageEngine(environment: machine.environment)
        let first = await refresh(Self.answer(), engine: engine)?.reading

        let second = await refresh(["plan_type": "prolite"], engine: engine)

        #expect(second?.reading == first)
        #expect(second?.problem == .unreadableResponse)
    }

    @Test func aRejectedTokenReadsAsAnExpiredLogin() async {
        machine.http.reply(to: Codex.usageURL, status: 401, body: Data("{}".utf8))

        let account = await UsageEngine(environment: machine.environment).refresh().accounts.first

        #expect(account?.problem == .loginExpired)
    }

    @Test func anotherErrorStatusIsAConnectionFailure() async {
        machine.http.reply(to: Codex.usageURL, status: 503, body: Data())

        let account = await UsageEngine(environment: machine.environment).refresh().accounts.first

        #expect(account?.problem == .connectionFailed)
    }

    /// `codex logout`, or an auth.json that lost its token.
    @Test func withNoAccessTokenNothingIsRequestedAndTheLoginReadsExpired() async {
        machine.writeJSON(["tokens": [:]], to: machine.path(".codex/auth.json"))

        let account = await UsageEngine(environment: machine.environment).refresh().accounts.first

        #expect(machine.http.requestCount == 0)
        #expect(account?.problem == .loginExpired)
    }

    // MARK: Several homes

    @Test func eachHomeIsReadWithItsOwnLoginAndKeepsItsOwnReading() async {
        machine.makeCodexAccount(".codex-work", token: "work-tok", accountID: "acct-2")
        machine.http.reply(to: Codex.usageURL, bearer: "tok", body: Fixture.body(Self.answer(primary: Self.window(used: 13))))
        machine.http.reply(to: Codex.usageURL, bearer: "work-tok", body: Fixture.body(Self.answer(primary: Self.window(used: 90))))

        let snapshot = await UsageEngine(environment: machine.environment).refresh()

        #expect(snapshot.accounts.map(\.name) == ["codex", "codex-work"])
        #expect(snapshot.accounts.map { $0.reading?.window("weekly")?.used } == [13, 90])
        #expect(Set(machine.http.requests.compactMap { $0.headers["ChatGPT-Account-Id"] }) == ["acct-1", "acct-2"])

        let restored = await UsageEngine(environment: machine.environment).restore()
        #expect(restored.accounts.map { $0.reading?.window("weekly")?.used } == [13, 90])
    }
}
