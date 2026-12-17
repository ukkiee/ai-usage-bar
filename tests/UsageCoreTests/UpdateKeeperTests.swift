import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// The record behind the update line, across checks and launches.
@Suite struct UpdateKeeperTests {
    private let page = "https://github.com/ukkiee/ai-usage-bar/releases/tag/v1.3.0"
    private let base = "https://github.com/ukkiee/ai-usage-bar/releases/download/v1.3.0/"

    private func latestReply() throws -> ReleaseReply {
        let digest = "sha256:" + String(repeating: "ab", count: 32)
        let assets: [[String: Any]] = ["AI-Usage-Bar-v1.3.0.dmg", "AI-Usage-Bar-v1.3.0.dmg.sig"].map {
            ["name": $0, "size": 10, "digest": digest, "browser_download_url": base + $0]
        }
        return ReleaseReply(status: 200, body: try JSONSerialization.data(withJSONObject: ["tag_name": "v1.3.0", "html_url": page, "assets": assets]))
    }

    private func environment(_ machine: FakeMachine, feed: any ReleaseFeed = ScriptedFeed(), launcher: any DetachedLauncher = NoUpdates()) -> Environment {
        var environment = machine.environment
        environment.updates = UpdatePorts(feed: feed, downloader: NoUpdates(), files: LocalUpdateFiles(), crypto: CryptoKitReleaseCrypto(), launcher: launcher)
        return environment
    }

    private let current = ReleaseVersion(bundleVersion: "1.2.0")

    @Test func aDueCheckIsSentOnceAndItsAnswerOutlivesTheLaunch() async throws {
        let machine = FakeMachine()
        let feed = ScriptedFeed(.success(try latestReply()))
        let keeper = UpdateKeeper(environment: environment(machine, feed: feed), current: current)
        guard case .ran(.newer) = await keeper.checkIfDue() else { Issue.record("no news"); return }
        #expect(await keeper.checkIfDue() == .notDue)
        #expect(feed.requests.count == 1)

        let next = UpdateKeeper(environment: environment(machine, feed: feed), current: current)
        let notice = await next.notice()
        #expect(notice?.version.description == "1.3.0")
        #expect(notice?.page.absoluteString == page)
        #expect(notice?.package?.diskImage.name == "AI-Usage-Bar-v1.3.0.dmg")
    }

    @Test func checkNowSendsWhenNotDue() async throws {
        let machine = FakeMachine()
        let feed = ScriptedFeed(.success(try latestReply()))
        let keeper = UpdateKeeper(environment: environment(machine, feed: feed), current: current)
        _ = await keeper.checkIfDue()
        #expect(await keeper.checkIfDue() == .notDue)
        guard case .ran(.newer) = await keeper.checkNow() else { Issue.record("not sent"); return }
        #expect(feed.requests.count == 2)
    }

    @Test func checkNowWaitsAsLongAsGitHubAsked() async throws {
        let machine = FakeMachine()
        let limited = ReleaseReply(status: 429, body: Data(), headers: ["Retry-After": "3600"])
        let feed = ScriptedFeed(.success(limited))
        let keeper = UpdateKeeper(environment: environment(machine, feed: feed), current: current)
        _ = await keeper.checkIfDue()
        #expect(feed.requests.count == 1)
        let until = machine.clock.now().addingTimeInterval(3600)
        machine.clock.advance(by: 3599)
        #expect(await keeper.checkNow() == .heldBack(until: until))
        #expect(feed.requests.count == 1)
        machine.clock.advance(by: 1)
        guard case .ran(.failed(.status(429), _)) = await keeper.checkNow() else { Issue.record("not sent once the wait was over"); return }
        #expect(feed.requests.count == 2)
    }

    @Test func checkNowTellsASkippedVersionAgainButAFailureKeepsTheSkip() async throws {
        let machine = FakeMachine()
        let feed = SwitchedFeed(.success(try latestReply()))
        let keeper = UpdateKeeper(environment: environment(machine, feed: feed), current: current)
        _ = await keeper.checkIfDue()
        await keeper.skip(ReleaseVersion(tag: "v1.3.0")!)
        feed.reply = .failure(.transport("offline"))
        _ = await keeper.checkNow()
        #expect(await keeper.notice() == nil)
        feed.reply = .success(try latestReply())
        machine.clock.advance(by: UpdateSchedule.retryAfterFailure)
        _ = await keeper.checkNow()
        #expect(await keeper.notice()?.version.description == "1.3.0")
        let next = UpdateKeeper(environment: environment(machine), current: current)
        #expect(await next.notice()?.version.description == "1.3.0")
    }

    @Test func checkNowDuringADueCheckJoinsItsRequest() async throws {
        let machine = FakeMachine()
        let feed = HeldFeed(.success(try latestReply()))
        let keeper = UpdateKeeper(environment: environment(machine, feed: feed), current: current)
        let due = Task { await keeper.checkIfDue() }
        try await machine.waitUntil("the due check's request is out") { feed.requests.count == 1 }
        let byHand = Task { await keeper.checkNow() }
        // Time for the press to reach the keeper while the request is held.
        try await Task.sleep(nanoseconds: 50_000_000)
        feed.release()
        guard case .ran(.newer) = try await machine.finish(due, "the due check ends"),
              case .ran(.newer) = try await machine.finish(byHand, "the check by hand ends") else { Issue.record("no news"); return }
        #expect(feed.requests.count == 1)
    }

    @Test func aRunWithoutAVersionSendsNothing() async {
        let machine = FakeMachine()
        let feed = ScriptedFeed()
        let keeper = UpdateKeeper(environment: environment(machine, feed: feed), current: nil)
        #expect(await keeper.checkIfDue() == .noVersion)
        #expect(feed.requests.isEmpty)
    }

    @Test func aSkipIsKeptAndALaterVersionIsToldAgain() async throws {
        let machine = FakeMachine()
        let keeper = UpdateKeeper(environment: environment(machine, feed: ScriptedFeed(.success(try latestReply()))), current: current)
        _ = await keeper.checkIfDue()
        await keeper.skip(ReleaseVersion(tag: "v1.3.0")!)
        let next = UpdateKeeper(environment: environment(machine), current: current)
        #expect(await next.notice() == nil)
    }

    /// The Menu-Bar Item's badge as the app builds it from the keeper's notice:
    /// on for a newer version, off once it is skipped, and off in a run that
    /// is that version.
    @Test func theMenuBarBadgeGoesWithASkipAndWithTheInstall() async throws {
        let machine = FakeMachine()
        let keeper = UpdateKeeper(environment: environment(machine, feed: ScriptedFeed(.success(try latestReply()))), current: current)
        _ = await keeper.checkIfDue()
        func badge(_ keeper: UpdateKeeper) async -> Bool {
            MenuBarModel(snapshot: Snapshot(), now: machine.clock.now(), updates: UpdateStatus(notice: await keeper.notice())).showsUpdateBadge
        }
        #expect(await badge(keeper))
        let installed = UpdateKeeper(environment: environment(machine), current: ReleaseVersion(bundleVersion: "1.3.0"))
        #expect(await badge(installed) == false)
        await keeper.skip(ReleaseVersion(tag: "v1.3.0")!)
        #expect(await badge(keeper) == false)
    }

    private func staged(_ machine: FakeMachine) throws -> PreparedUpdate {
        let stage = machine.root + "/Applications/.ai-usage-bar-update.abc"
        try FileManager.default.createDirectory(atPath: stage + "/AI Usage Bar.app", withIntermediateDirectories: true)
        return PreparedUpdate(version: ReleaseVersion(tag: "1.3.0")!, installed: machine.root + "/Applications/AI Usage Bar.app", stage: stage,
                              newBundle: stage + "/AI Usage Bar.app", backup: stage + "/previous.app")
    }

    @Test func theVersionIsWrittenBeforeTheWaiterStartsAndTheNextLaunchReadsItOnce() async throws {
        let machine = FakeMachine()
        let launcher = RecordingLauncher(statePath: machine.state + "/updates.json")
        let keeper = UpdateKeeper(environment: environment(machine, launcher: launcher), current: current)
        let update = try staged(machine)
        #expect(try await keeper.handOver(update, waitingFor: 4242).get() == ())
        #expect(launcher.recordAtLaunch?.contains("\"installing\":\"1.3.0\"") == true)
        #expect(launcher.launches.first?.executable == UpdateSwap.shell)
        #expect(launcher.launches.first?.arguments == UpdateSwap.arguments(update, waitingFor: 4242))

        let notSwapped = UpdateKeeper(environment: environment(machine), current: current)
        #expect(await notSwapped.launched() == .notInstalled(ReleaseVersion(tag: "1.3.0")!))
        #expect(await notSwapped.launched() == .none)
        #expect(await UpdateKeeper(environment: environment(machine), current: current).launched() == .none)
    }

    @Test func theSwappedVersionReadsAsInstalled() async throws {
        let machine = FakeMachine()
        let keeper = UpdateKeeper(environment: environment(machine, launcher: RecordingLauncher(statePath: "")), current: current)
        _ = await keeper.handOver(try staged(machine), waitingFor: 4242)
        let swapped = UpdateKeeper(environment: environment(machine), current: ReleaseVersion(bundleVersion: "1.3.0"))
        #expect(await swapped.launched() == .installed(ReleaseVersion(tag: "1.3.0")!))
    }

    @Test func aWaiterThatDoesNotStartLeavesNoRecordAndNoStage() async throws {
        let machine = FakeMachine()
        let keeper = UpdateKeeper(environment: environment(machine), current: current)
        let update = try staged(machine)
        guard case .failure(.waiter) = await keeper.handOver(update, waitingFor: 4242) else { Issue.record("handed over without a waiter"); return }
        #expect(!FileManager.default.fileExists(atPath: update.stage))
        #expect(await UpdateKeeper(environment: environment(machine), current: current).launched() == .none)
    }

    @Test func aRecordThatCannotBeWrittenStopsTheHandOver() async throws {
        let machine = FakeMachine()
        let launcher = RecordingLauncher(statePath: "")
        // A file where the state folder should be: nothing can be written in it.
        try Data().write(to: URL(fileURLWithPath: machine.state))
        let keeper = UpdateKeeper(environment: environment(machine, launcher: launcher), current: current)
        let update = try staged(machine)
        guard case .failure(.record) = await keeper.handOver(update, waitingFor: 4242) else { Issue.record("handed over unrecorded"); return }
        #expect(launcher.launches.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: update.stage))
    }

    @Test func valuesTheAppWouldNotWriteReadAsAbsent() async throws {
        let machine = FakeMachine()
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        machine.writeJSON([
            "latest": ["version": "1.3.0", "tag": "v1.3.0", "page": "https://example.com/releases/v1.3.0"],
            "skipped": "soon", "installing": "1.3.0-beta", "lastFailed": 1_800_000_000, "failures": "many",
        ], to: machine.state + "/updates.json")
        let keeper = UpdateKeeper(environment: environment(machine), current: current)
        #expect(await keeper.notice() == nil)
        #expect(await keeper.launched() == .none)
    }
}

final class ScriptedFeed: ReleaseFeed, @unchecked Sendable {
    private let lock = NSLock()
    private let reply: Result<ReleaseReply, ReleaseFetchFailure>
    private var sent: [ReleaseRequest] = []

    init(_ reply: Result<ReleaseReply, ReleaseFetchFailure> = .failure(.transport("offline"))) {
        self.reply = reply
    }

    var requests: [ReleaseRequest] { lock.withLock { sent } }

    func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure> {
        lock.withLock { sent.append(request) }
        return reply
    }
}

/// Answers whatever `reply` holds when asked.
private final class SwitchedFeed: ReleaseFeed, @unchecked Sendable {
    private let lock = NSLock()
    private var held: Result<ReleaseReply, ReleaseFetchFailure>

    init(_ reply: Result<ReleaseReply, ReleaseFetchFailure>) {
        held = reply
    }

    var reply: Result<ReleaseReply, ReleaseFetchFailure> {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }

    func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure> { reply }
}

/// Holds every request until `release()`, as a slow network would.
private final class HeldFeed: ReleaseFeed, @unchecked Sendable {
    private let lock = NSLock()
    private let reply: Result<ReleaseReply, ReleaseFetchFailure>
    private var sent: [ReleaseRequest] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var released = false

    init(_ reply: Result<ReleaseReply, ReleaseFetchFailure>) {
        self.reply = reply
    }

    var requests: [ReleaseRequest] { lock.withLock { sent } }

    func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure> {
        await withCheckedContinuation { continuation in
            let goes = lock.withLock {
                sent.append(request)
                if !released { waiting.append(continuation) }
                return released
            }
            if goes { continuation.resume() }
        }
        return reply
    }

    func release() {
        let held = lock.withLock {
            released = true
            defer { waiting = [] }
            return waiting
        }
        for continuation in held { continuation.resume() }
    }
}

/// Starts nothing; notes what it was asked and what the record file said then.
private final class RecordingLauncher: DetachedLauncher, @unchecked Sendable {
    let statePath: String
    private let lock = NSLock()
    private var asked: [(executable: String, arguments: [String])] = []
    private var seen: String?

    init(statePath: String) {
        self.statePath = statePath
    }

    var launches: [(executable: String, arguments: [String])] { lock.withLock { asked } }
    var recordAtLaunch: String? { lock.withLock { seen } }

    func launch(_ executable: String, _ arguments: [String]) -> Result<Int32, DetachedLaunchFailure> {
        let record = try? String(contentsOfFile: statePath, encoding: .utf8)
        lock.withLock {
            asked.append((executable, arguments))
            seen = record
        }
        return .success(99999)
    }
}
