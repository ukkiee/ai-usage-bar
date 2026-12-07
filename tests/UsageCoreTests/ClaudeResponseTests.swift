import Foundation
import Testing
@testable import UsageCore

/// How a Claude usage answer becomes a Usage Reading (AC-8, AC-10), observed
/// through the engine's snapshot and the menu-bar model.
@Suite struct ClaudeResponseTests {
    static let now = FakeMachine.sampleMoment                   // 2026-12-01T09:14:03Z
    static let sessionReset = "2026-12-01T11:24:03Z"            // now + 2h10m
    static let weeklyReset = "2026-12-06T19:00:00Z"
    static let scopedReset = "2026-12-06T18:59:59Z"

    static func limit(_ kind: String, _ percent: Any?, _ resetsAt: Any? = nil, model: String? = nil) -> [String: Any] {
        var limit: [String: Any] = ["kind": kind]
        limit["percent"] = percent ?? NSNull()
        limit["resets_at"] = resetsAt ?? NSNull()
        if let model { limit["scope"] = ["model": ["id": NSNull(), "display_name": model]] }
        return limit
    }

    static var live: [String: Any] {
        [
            "limits": [
                limit("session", 47, sessionReset),
                limit("weekly_all", 77, weeklyReset),
                limit("weekly_scoped", 66, scopedReset, model: "Fable"),
            ],
            "five_hour": ["utilization": 47.0, "resets_at": sessionReset],
            "seven_day": ["utilization": 77.0, "resets_at": weeklyReset],
        ]
    }

    static func legacy(fiveHour: [String: Any]? = ["utilization": 47.0, "resets_at": sessionReset],
                       sevenDay: [String: Any]? = ["utilization": 77.0, "resets_at": weeklyReset]) -> [String: Any] {
        var body: [String: Any] = [:]
        body["five_hour"] = fiveHour ?? NSNull()
        body["seven_day"] = sevenDay ?? NSNull()
        return body
    }

    let machine = FakeMachine()
    let engine: UsageEngine

    init() {
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth())
        engine = UsageEngine(environment: machine.environment)
    }

    @discardableResult
    func answer(_ body: [String: Any]) async -> Snapshot {
        machine.http.reply(to: Claude.usageURL, body: Fixture.body(body))
        return await engine.refresh()
    }

    func reading(_ body: [String: Any]) async -> UsageReading? {
        await answer(body).accounts.first?.reading
    }

    func ids(_ body: [String: Any]) async -> [String]? {
        await reading(body)?.windows.map(\.id)
    }

    func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    // MARK: limits[]

    @Test func windowsCarryStableIdentitiesInResponseOrder() async {
        #expect(await ids(Self.live) == ["session", "weekly", "weekly_scoped:Fable"])
    }

    @Test func usedSharesAndResetsSurviveTheMapping() async {
        let windows = await reading(Self.live)?.windows ?? []

        #expect(windows.map(\.used) == [47, 77, 66])
        #expect(windows.map(\.resetsAt) == [date(Self.sessionReset), date(Self.weeklyReset), date(Self.scopedReset)])
    }

    @Test func aWindowWithNoNumericShareIsLeftOut() async {
        #expect(await ids(["limits": [Self.limit("session", nil, Self.sessionReset),
                                      Self.limit("weekly_all", 77, Self.weeklyReset)]]) == ["weekly"])
    }

    @Test func anUnknownKindIsIgnored() async {
        #expect(await ids(["limits": [Self.limit("monthly_all", 12, Self.weeklyReset),
                                      Self.limit("session", 47, Self.sessionReset)]]) == ["session"])
    }

    @Test func aScopedWindowWithoutAModelNameIsDropped() async {
        #expect(await ids(["limits": [Self.limit("weekly_scoped", 66, Self.weeklyReset),
                                      Self.limit("weekly_all", 10, Self.weeklyReset)]]) == ["weekly"])
    }

    @Test func twoScopedWindowsStayApart() async {
        #expect(await ids(["limits": [Self.limit("weekly_scoped", 66, Self.weeklyReset, model: "Fable"),
                                      Self.limit("weekly_scoped", 12, Self.weeklyReset, model: "Opus")]])
                == ["weekly_scoped:Fable", "weekly_scoped:Opus"])
    }

    /// The measured Fable window is `is_active: false` at 0% and is still shown.
    @Test func isActiveIsNotConsulted() async {
        var fable = Self.limit("weekly_scoped", 0, Self.scopedReset, model: "Fable")
        fable["is_active"] = false
        #expect(await ids(["limits": [fable]]) == ["weekly_scoped:Fable"])
    }

    @Test func anAnswerWithNoWindowsLeavesThePreviousReadingStanding() async {
        let first = await reading(Self.live)

        let snapshot = await answer(["limits": []])

        #expect(snapshot.accounts.first?.reading == first)
        #expect(snapshot.accounts.first?.problem == .unreadableResponse)
    }

    @Test func anAnswerThatIsNotJSONLeavesThePreviousReadingStanding() async {
        let first = await reading(Self.live)
        machine.http.reply(to: Claude.usageURL, body: Data("<html>".utf8))

        let snapshot = await engine.refresh()

        #expect(snapshot.accounts.first?.reading == first)
        #expect(snapshot.accounts.first?.problem == .unreadableResponse)
    }

    // MARK: Clamping (AC-10)

    @Test func aShareAbove100IsClampedTo100AndLogged() async {
        let used = await reading(["limits": [Self.limit("weekly_all", 130, Self.weeklyReset)]])?.windows.first?.used

        #expect(used == 100)
        #expect(machine.log.text.contains("clamped"))
    }

    @Test func aNegativeShareIsClampedToZeroAndLogged() async {
        let used = await reading(["limits": [Self.limit("weekly_all", -3, Self.weeklyReset)]])?.windows.first?.used

        #expect(used == 0)
        #expect(machine.log.text.contains("clamped"))
    }

    @Test func aShareInsideTheRangePassesSilently() async {
        _ = await reading(["limits": [Self.limit("weekly_all", 47, Self.weeklyReset)]])

        #expect(machine.log.messages.isEmpty)
    }

    // MARK: Resets (AC-10)

    @Test(arguments: [
        "2026-12-01T08:14:03Z",   // an hour ago
        "2026-12-30T09:14:03Z",   // 29 days ahead
    ])
    func aPlausibleResetIsKept(_ iso: String) async {
        let reset = await reading(["limits": [Self.limit("weekly_all", 47, iso)]])?.windows.first?.resetsAt

        #expect(reset == date(iso))
    }

    @Test(arguments: [
        "2027-01-10T09:14:03Z",   // 40 days ahead
        "2026-11-30T08:14:03Z",   // 25 hours ago
        "1970-01-01T05:00:00Z",   // a relative 18000 s read as a moment
        "3026-12-01T09:14:03Z",   // a millisecond epoch read as seconds
    ])
    func anImplausibleResetIsDiscardedButTheWindowStays(_ iso: String) async {
        let window = await reading(["limits": [Self.limit("weekly_all", 47, iso)]])?.windows.first

        #expect(window?.used == 47)
        #expect(window?.resetsAt == nil)
        #expect(machine.log.text.lowercased().contains("discard"))
    }

    @Test func anUnreadableResetLeavesTheWindowWithoutACountdown() async {
        let window = await reading(["limits": [Self.limit("weekly_all", 47, "whenever")]])?.windows.first

        #expect(window?.used == 47)
        #expect(window?.resetsAt == nil)
        #expect(machine.log.text.contains("whenever"))
    }

    @Test func aResetThatIsNotAStringLeavesTheWindowWithoutACountdown() async {
        let window = await reading(["limits": [Self.limit("weekly_all", 47, 1_796_130_000)]])?.windows.first

        #expect(window?.used == 47)
        #expect(window?.resetsAt == nil)
    }

    // MARK: The older top-level fields (AC-8)

    @Test func theOlderFieldsProduceTheSessionAndWeeklyWindowsTheLimitsWould() async {
        let fromLimits = await reading(Self.live)?.windows.prefix(2)
        let fromLegacy = await reading(Self.legacy())?.windows

        #expect(fromLegacy.map(Array.init) == fromLimits.map(Array.init))
    }

    @Test func theOlderFieldsAreReadOnlyWhenLimitsIsAbsent() async {
        #expect(await ids(Self.live) == ["session", "weekly", "weekly_scoped:Fable"])
    }

    @Test(arguments: [120.0, 140.0, -3.0])
    func aLegacyShareOutsideTheScaleKeepsThePreviousReading(_ utilization: Double) async {
        let first = await reading(Self.live)

        let snapshot = await answer(Self.legacy(fiveHour: ["utilization": utilization, "resets_at": Self.sessionReset]))

        #expect(snapshot.accounts.first?.reading == first)
        #expect(snapshot.accounts.first?.problem == .unreadableResponse)
    }

    @Test func theFieldThatBrokeTheScaleIsNamedInTheLog() async {
        await answer(Self.legacy(sevenDay: ["utilization": 140.0, "resets_at": Self.weeklyReset]))

        #expect(machine.log.text.contains("seven_day"))
        #expect(machine.log.text.contains("140"))
    }

    @Test(arguments: [0.0, 100.0])
    func theEndsOfTheScaleAreReadings(_ utilization: Double) async {
        let used = await reading(Self.legacy(fiveHour: ["utilization": utilization, "resets_at": Self.sessionReset]))?
            .window("session")?.used

        #expect(used == utilization)
    }

    /// Range checks cannot establish scale: 0.75 meaning 75% sits inside 0–100.
    @Test func aFractionalUtilizationIsReadAsAPercentage() async {
        let snapshot = await answer(Self.legacy(sevenDay: ["utilization": 0.75, "resets_at": Self.weeklyReset]))

        #expect(snapshot.accounts.first?.reading?.window("weekly")?.used == 0.75)
        #expect(MenuBarModel(snapshot: snapshot, now: Self.now).items.map(\.text) == ["99%"])
    }

    @Test func aWindowTheOlderFieldsDoNotCarryIsAbsent() async {
        #expect(await ids(Self.legacy(sevenDay: nil)) == ["session"])
    }

    @Test func aLegacyShareThatIsNotANumberLeavesThatWindowOut() async {
        #expect(await ids(Self.legacy(fiveHour: ["utilization": "lots", "resets_at": Self.sessionReset])) == ["weekly"])
    }

    @Test func theOlderFieldsCarryTheSameResetValidation() async {
        let session = await reading(Self.legacy(fiveHour: ["utilization": 47.0, "resets_at": "3026-07-23T10:20:00Z"]))?
            .window("session")

        #expect(session?.used == 47)
        #expect(session?.resetsAt == nil)
    }

    // MARK: Plan

    @Test(arguments: [
        ("default_claude_max_20x", "max", "Ultra"),
        ("default_claude_max_5x", "max", "Max"),
        ("claude_max_20x", nil, "Ultra"),
        ("default_claude_max_5x", nil, "Max"),
        ("default_claude_team", "max", "Team"),
        ("default_claude_ai", "pro", "Pro"),
        ("default_claude_ai", nil, ""),
        (nil, "pro", "Pro"),
        (nil, "max", "Max"),
        (nil, "ultra", "Ultra"),
        // An unknown name keeps its spelling; only its first letter is raised.
        ("future_enterprise", "max", "Future_enterprise"),
        ("default_claude_ai", "futurePlus", "FuturePlus"),
        (nil, "futurePlus", "FuturePlus"),
    ] as [(String?, String?, String)])
    func thePlanComesFromTheTierElseTheSubscription(tier: String?, subscription: String?, plan: String) async {
        var oauth = Claude.oauth()
        oauth["rateLimitTier"] = tier ?? NSNull()
        oauth["subscriptionType"] = subscription ?? NSNull()
        machine.keychainCredential(oauth)

        #expect(await reading(Self.live)?.plan == plan)
    }
}
