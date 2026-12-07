import Foundation
import Testing
@testable import UsageCore

/// What is kept between refreshes and restarts, and how a kept Reading ages
/// (AC-10): carry forward, decay, the stored last reading.
@Suite struct ReadingLifecycleTests {
    static let t0 = FakeMachine.sampleMoment                      // 2026-12-01T09:14:03Z
    static let hour: TimeInterval = 3600
    static let day: TimeInterval = 86_400
    static let sessionReset = "2026-12-01T11:24:03Z"              // t0 + 2h10m
    static let weeklyReset = "2026-12-04T09:14:03Z"               // t0 + 3d

    static func answer(session: Any? = sessionReset, weeklyUsed: Double = 77, weekly: Any? = weeklyReset) -> [String: Any] {
        ["limits": [
            ClaudeResponseTests.limit("session", 47, session),
            ClaudeResponseTests.limit("weekly_all", weeklyUsed, weekly),
            ClaudeResponseTests.limit("weekly_scoped", 66, weekly, model: "Fable"),
        ]]
    }

    let machine = FakeMachine()

    init() {
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth(expiresAtMs: 4_000_000_000_000))
    }

    func engine() -> UsageEngine { UsageEngine(environment: machine.environment) }

    @discardableResult
    func refresh(_ engine: UsageEngine, _ body: [String: Any]? = answer(), at moment: Date? = nil) async -> Snapshot {
        if let moment { machine.clock.set(moment) }
        if let body {
            machine.http.reply(to: Claude.usageURL, body: Fixture.body(body))
        } else {
            machine.http.reply(to: Claude.usageURL, .error(.unreachable("offline")))
        }
        return await engine.refresh()
    }

    func menuBar(_ snapshot: Snapshot) -> [String] {
        MenuBarModel(snapshot: snapshot, now: machine.clock.now()).items.map(\.text)
    }

    func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    var stateFile: String { machine.state + "/readings.json" }

    // MARK: Stored last reading

    @Test func theLastReadingIsShownAgainRightAfterARestart() async {
        let first = await refresh(engine()).accounts.first?.reading
        machine.clock.set(Self.t0.addingTimeInterval(60))

        let restored = await engine().restore()

        #expect(restored.accounts.first?.reading == first)
        #expect(restored.accounts.first?.reading?.capturedAt == Self.t0)
        #expect(menuBar(restored) == ["23%"])
    }

    @Test func beforeAnyReadingTheMenuBarShowsADash() async {
        let restored = await engine().restore()

        #expect(menuBar(restored) == ["–"])
    }

    @Test(arguments: [
        "not text \u{FF}",
        "{}",
        #"{"현재 세션": 1784802000}"#,
        #"{"anything": {"provider": "claude"}}"#,
        "[]",
    ])
    func aStoredFileThatIsNotAReadingReadsAsNoReading(_ contents: String) async {
        try! FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try! Data(contents.utf8).write(to: URL(fileURLWithPath: stateFile))

        let restored = await engine().restore()
        let refreshed = await refresh(engine())

        #expect(restored.accounts.first?.reading == nil)
        #expect(menuBar(refreshed) == ["23%"])
    }

    @Test func aStoredResetIsNotPutBackThroughThePlausibilityRange() async {
        await refresh(engine(), Self.answer(weekly: "2026-12-01T10:14:03Z"))
        machine.clock.set(Self.t0.addingTimeInterval(9 * Self.day))

        let restored = await engine().restore()

        #expect(restored.accounts.first?.reading?.window("weekly")?.resetsAt == date("2026-12-01T10:14:03Z"))
        #expect(menuBar(restored) == ["~100%"])
    }

    @Test func aFailedRefreshNeverRewritesTheStoredReading() async {
        let live = engine()
        let first = await refresh(live).accounts.first?.reading

        await refresh(live, nil, at: date(Self.sessionReset).addingTimeInterval(Self.hour))
        let restored = await engine().restore()

        #expect(restored.accounts.first?.reading == first)
    }

    @Test func aFailedRefreshKeepsTheReadingOnScreenAndSaysWhy() async {
        let live = engine()
        let first = await refresh(live).accounts.first?.reading

        let failed = await refresh(live, nil, at: Self.t0.addingTimeInterval(60))

        #expect(failed.accounts.first?.reading == first)
        #expect(failed.accounts.first?.problem == .connectionFailed)
    }

    @Test func anExpiredTokenKeepsTheReadingTheSameWayAnUnreachableEndpointDoes() async {
        let live = engine()
        let first = await refresh(live).accounts.first?.reading
        machine.keychainCredential(Claude.oauth(expiresAtMs: 1_000))

        let failed = await refresh(live, at: Self.t0.addingTimeInterval(60))

        #expect(failed.accounts.first?.reading == first)
        #expect(failed.accounts.first?.problem == .loginExpired)
    }

    // MARK: Carry forward

    @Test func aResetThatFailsValidationKeepsTheOneAlreadyStored() async {
        let live = engine()
        await refresh(live)

        let second = await refresh(live, Self.answer(session: "whenever"))

        #expect(second.accounts.first?.reading?.window("session")?.resetsAt == date(Self.sessionReset))
    }

    @Test func anOutageRunningPastTheCarriedResetStillDecaysTheWindow() async {
        let live = engine()
        await refresh(live)
        await refresh(live, Self.answer(weekly: "whenever"))

        let late = await refresh(live, nil, at: date(Self.weeklyReset).addingTimeInterval(Self.hour))

        #expect(menuBar(late) == ["~100%"])
    }

    @Test func aCarriedResetThatHasAlreadyPassedIsNotCarried() async {
        let live = engine()
        await refresh(live)

        let late = await refresh(live, Self.answer(session: "whenever"), at: date(Self.sessionReset).addingTimeInterval(Self.hour))

        #expect(late.accounts.first?.reading?.window("session")?.resetsAt == nil)
    }

    @Test func usedSharesAlwaysComeFromTheNewAnswer() async {
        let live = engine()
        await refresh(live)

        let louder = await refresh(live, Self.answer(weeklyUsed: 91))

        #expect(louder.accounts.first?.reading?.window("weekly")?.used == 91)
    }

    @Test func aWindowWithNoResetFromEitherSourceHasNone() async {
        let first = await refresh(engine(), Self.answer(session: "whenever"))

        #expect(first.accounts.first?.reading?.window("session")?.resetsAt == nil)
    }

    // MARK: Decay

    @Test func aWindowWhoseResetHasPassedShowsAllOfItLeft() async {
        let snapshot = await refresh(engine())

        let later = MenuBarModel(snapshot: snapshot, now: date(Self.weeklyReset).addingTimeInterval(Self.hour))

        #expect(later.items.map(\.text) == ["~100%"])
    }

    @Test func aWindowWhoseResetIsStillAheadIsUntouched() async {
        let snapshot = await refresh(engine())

        let later = MenuBarModel(snapshot: snapshot, now: date(Self.weeklyReset).addingTimeInterval(-Self.hour))

        #expect(later.items.map(\.text) == ["~23%"])
    }

    @Test func aWindowWithNoResetIsUntouched() async {
        let snapshot = await refresh(engine(), Self.answer(weekly: NSNull()))

        let later = MenuBarModel(snapshot: snapshot, now: Self.t0.addingTimeInterval(30 * Self.day))

        #expect(later.items.map(\.text) == ["~23%"])
    }

    /// The share was measured after that Reset; zeroing it would underreport usage.
    @Test func aResetAlreadyPastWhenCapturedIsLeftAlone() async {
        let snapshot = await refresh(engine(), Self.answer(weekly: "2026-12-01T08:14:03Z"))

        let later = MenuBarModel(snapshot: snapshot, now: Self.t0.addingTimeInterval(Self.hour))

        #expect(later.items.map(\.text) == ["~23%"])
    }

    @Test func decayingTwiceChangesNothingMoreAndKeepsIdentities() {
        let reading = UsageReading(provider: .claude, plan: "Max 20x", windows: [
            UsageWindow(id: "session", used: 47, resetsAt: Self.t0.addingTimeInterval(Self.hour)),
            UsageWindow(id: "weekly_scoped:Fable", label: "Fable", used: 66, resetsAt: Self.t0.addingTimeInterval(Self.hour)),
            UsageWindow(id: "weekly", used: 77, resetsAt: Self.t0.addingTimeInterval(3 * Self.day)),
        ], capturedAt: Self.t0)
        let at = Self.t0.addingTimeInterval(2 * Self.hour)

        let once = ReadingRules.decayed(reading, at: at)

        #expect(once.windows.map(\.used) == [0, 0, 77])
        #expect(once.windows.map(\.resetsAt) == [nil, nil, Self.t0.addingTimeInterval(3 * Self.day)])
        #expect(once.windows.map(\.id) == ["session", "weekly_scoped:Fable", "weekly"])
        #expect(once.windows.map(\.label) == ["", "Fable", ""])
        #expect(ReadingRules.decayed(once, at: at) == once)
    }
}
