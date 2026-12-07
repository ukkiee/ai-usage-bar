import Foundation
import Testing
@testable import UsageCore

/// When refreshes happen and that only one runs at a time (AC-31, AC-20 dedup).
@Suite(.timeLimit(.minutes(1))) struct RefreshScheduleTests {
    let machine = FakeMachine()

    init() {
        machine.makeClaudeHome()
        machine.keychainCredential(Claude.oauth(expiresAtMs: 4_000_000_000_000))
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
    }

    /// The second call must come back while the first one's reply is still
    /// held; a broken guard sends a second request that is held too, and the
    /// bounded wait lets every reply go and fails instead of hanging.
    @Test func aRefreshAskedForWhileOneIsRunningStartsNoSecondRequest() async throws {
        let engine = UsageEngine(environment: machine.environment)
        machine.http.holdReplies()

        let first = Task { await engine.refresh() }
        try await machine.waitUntil("the first refresh's request is out") { machine.http.heldCount == 1 }
        let during = try await machine.finish(Task { await engine.refresh() }, "the second refresh comes back at once")
        let requestsWhileRunning = machine.http.requestCount
        machine.http.releaseReplies()
        let finished = await first.value

        #expect(during.isRefreshing)
        #expect(requestsWhileRunning == 1)
        #expect(machine.http.requestCount == 1)
        #expect(!finished.isRefreshing)
    }

    @Test func theSchedulerRefreshesRightAwayThenEveryFiveMinutes() async throws {
        let scheduler = RefreshScheduler(engine: UsageEngine(environment: machine.environment), clock: machine.clock)

        await scheduler.start()
        try await machine.waitUntil("the first refresh ends and the scheduler sleeps") { machine.http.requestCount == 1 && machine.clock.sleeperCount == 1 }
        #expect(machine.http.requestCount == 1)

        machine.clock.advance(by: 299)
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(machine.http.requestCount == 1)

        machine.clock.advance(by: 1)
        try await machine.waitUntil("the second refresh asks") { machine.http.requestCount == 2 }
        #expect(machine.clock.requestedSleeps.allSatisfy { $0 == 300 })
        await scheduler.stop()
    }

    @Test func wakingFromSleepRefreshesAtOnce() async throws {
        let scheduler = RefreshScheduler(engine: UsageEngine(environment: machine.environment), clock: machine.clock)
        await scheduler.start()
        try await machine.waitUntil("the first refresh ends and the scheduler sleeps") { machine.http.requestCount == 1 && machine.clock.sleeperCount == 1 }

        await scheduler.systemDidWake()

        #expect(machine.http.requestCount == 2)
        await scheduler.stop()
    }

    @Test func theManualEntryPointRefreshesAndHandsBackTheSnapshot() async {
        let scheduler = RefreshScheduler(engine: UsageEngine(environment: machine.environment), clock: machine.clock)

        let snapshot = await scheduler.refreshNow()

        #expect(machine.http.requestCount == 1)
        #expect(MenuBarModel(snapshot: snapshot, now: machine.clock.now()).items.map(\.text) == ["69%"])
    }

    @Test func everySnapshotReachesTheObserver() async throws {
        let seen = SnapshotLog()
        let scheduler = RefreshScheduler(engine: UsageEngine(environment: machine.environment), clock: machine.clock) { snapshot in
            seen.append(snapshot)
        }

        _ = await scheduler.refreshNow()

        try await machine.waitUntil("the observer sees the finished refresh") {
            seen.all.last.map { !$0.isRefreshing && MenuBarModel(snapshot: $0, now: machine.clock.now()).items.map(\.text) == ["69%"] } ?? false
        }
        #expect(seen.all.contains { $0.isRefreshing })
    }
}

final class SnapshotLog: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [Snapshot] = []
    func append(_ snapshot: Snapshot) { lock.withLock { snapshots.append(snapshot) } }
    var all: [Snapshot] { lock.withLock { snapshots } }
}
