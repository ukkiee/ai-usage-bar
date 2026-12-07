import Foundation
import Testing
@testable import UsageCore

/// The five-minute refreshes start on a fixed grid from the first one, however
/// long each refresh takes (AC-31: twelve an hour).
@Suite(.timeLimit(.minutes(1))) struct RefreshGridTests {
    let machine = FakeMachine()

    init() {
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth(expiresAtMs: 4_000_000_000_000))
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.holdReplies()
    }

    /// Starts the scheduler and returns the clock reading its first refresh asked at.
    func start(_ scheduler: RefreshScheduler) async throws -> TimeInterval {
        let origin = machine.clock.uptime()
        await scheduler.start()
        try await machine.waitUntil("the first refresh asks") { machine.http.heldCount == 1 }
        return origin
    }

    /// The refresh in flight takes `seconds` of clock time; `meanwhile` runs
    /// before its reply. Returns once the scheduler sleeps again.
    func finishRefresh(taking seconds: Double, meanwhile: () -> Void = {}) async throws {
        machine.clock.advance(by: seconds)
        meanwhile()
        machine.http.releaseReplies()
        try await machine.waitUntil("the scheduler sleeps again") { machine.clock.sleeperCount == 1 }
        machine.http.holdReplies()
    }

    /// Moves the clock ten seconds at a time until the scheduler wakes, and
    /// returns when its refresh asked, in seconds from `origin`.
    func nextStart(from origin: TimeInterval) async throws -> TimeInterval {
        for _ in 0..<500 {
            machine.clock.advance(by: 10)
            if machine.clock.sleeperCount == 0 {
                try await machine.waitUntil("the next refresh asks") { machine.http.heldCount == 1 }
                return machine.clock.uptime() - origin
            }
        }
        Issue.record("the scheduler never woke")
        throw WaitTimedOut(what: "the scheduler wakes")
    }

    @Test func aRefreshThatTakesTwentySecondsDoesNotPushTheNextOneBack() async throws {
        let scheduler = RefreshScheduler(engine: UsageEngine(environment: machine.environment), clock: machine.clock)
        let origin = try await start(scheduler)
        var starts = [machine.clock.uptime() - origin]
        try await finishRefresh(taking: 20)
        for _ in 0..<2 {
            starts.append(try await nextStart(from: origin))
            try await finishRefresh(taking: 20)
        }
        await scheduler.stop()

        #expect(starts == [0, 300, 600])
    }

    @Test func aRefreshThatRunsPastTheNextSlotSkipsItInsteadOfOverlapping() async throws {
        let scheduler = RefreshScheduler(engine: UsageEngine(environment: machine.environment), clock: machine.clock)
        let origin = try await start(scheduler)
        try await finishRefresh(taking: 310)
        let second = try await nextStart(from: origin)
        try await finishRefresh(taking: 20)
        let third = try await nextStart(from: origin)
        await scheduler.stop()

        #expect([second, third] == [600, 900])
        #expect(machine.http.requestCount == 3)
    }

    /// The wall clock set back a day, then a long sleep of the Mac: each wait
    /// stays within one interval and the grid holds.
    @Test func clockJumpsKeepEachWaitWithinOneInterval() async throws {
        let scheduler = RefreshScheduler(engine: UsageEngine(environment: machine.environment), clock: machine.clock)
        let origin = try await start(scheduler)
        let wall = machine.clock.now()
        try await finishRefresh(taking: 20) { machine.clock.set(wall.addingTimeInterval(-86_400)) }
        let second = try await nextStart(from: origin)
        try await finishRefresh(taking: 10_000)
        let third = try await nextStart(from: origin)
        await scheduler.stop()

        #expect([second, third] == [300, 10_500])
        #expect(machine.clock.requestedSleeps.allSatisfy { $0 > 0 && $0 <= RefreshScheduler.interval })
    }
}
