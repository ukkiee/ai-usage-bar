import Foundation

/// The update check and Install and Relaunch for the running app: one record
/// in the state folder, read once and written after every change. The app
/// asks it on its refresh rounds (`RefreshScheduler`), when the user presses
/// a button on the update line, and from "Check Now" in the settings.
public actor UpdateKeeper {
    public enum CheckRun: Equatable, Sendable {
        /// The app has no readable version (`swift run`): nothing was sent.
        case noVersion
        case notDue
        case ran(UpdateCheckOutcome)
    }

    /// What "Check Now" did.
    public enum CheckByHand: Equatable, Sendable {
        /// The app has no readable version (`swift run`): nothing was sent.
        case noVersion
        /// GitHub asked to wait until then after the latest failure: nothing was sent.
        case heldBack(until: Date)
        case ran(UpdateCheckOutcome)
    }

    let environment: Environment
    /// This app's CFBundleShortVersionString; nil when it does not read.
    public let current: ReleaseVersion?
    private let store: UpdateRecordStore
    private var record: UpdateRecord?
    /// The request out now; a second check in the meantime waits for it.
    private var inFlight: Task<UpdateCheckOutcome, Never>?

    public init(environment: Environment, current: ReleaseVersion?) {
        self.environment = environment
        self.current = current
        store = UpdateRecordStore(environment: environment)
    }

    private var ports: UpdatePorts { environment.updates }

    private func loaded() -> UpdateRecord {
        if let record { return record }
        let read = store.load()
        record = read
        return read
    }

    private func keep(_ next: UpdateRecord) {
        record = next
        store.save(next)
    }

    /// Once at launch: what became of an install handed to the waiter by the
    /// run before. The record forgets it here, so it is told once.
    public func launched() -> UpdateAftermath {
        var next = loaded()
        let aftermath = UpdateAftermath.after(installing: next.installing, current: current)
        if next.installing != nil {
            next.installing = nil
            keep(next)
        }
        return aftermath
    }

    /// The release the panel tells about, if any.
    public func notice() -> LatestRelease? {
        guard let current else { return nil }
        return loaded().notice(current: current)
    }

    /// Sends the check when it is due. A call while a check is out sends nothing.
    public func checkIfDue() async -> CheckRun {
        guard let current else { return .noVersion }
        guard inFlight == nil, UpdateSchedule.isDue(loaded(), now: environment.clock.now()) else { return .notDue }
        return .ran(await check(current))
    }

    /// "Check Now": sent whether due or not, unless GitHub asked to wait. A
    /// check already out is joined, not sent again. A newer release found is
    /// told about even if it was skipped.
    public func checkNow() async -> CheckByHand {
        guard let current else { return .noVersion }
        if inFlight == nil, let until = UpdateSchedule.heldBack(loaded(), now: environment.clock.now()) { return .heldBack(until: until) }
        let outcome = await check(current)
        let next = loaded().afterCheckByHand(outcome)
        if next != loaded() { keep(next) }
        return .ran(outcome)
    }

    /// One request at a time: a call while one is out gets its outcome.
    private func check(_ current: ReleaseVersion) async -> UpdateCheckOutcome {
        if let inFlight { return await inFlight.value }
        let task = Task { await self.send(current) }
        inFlight = task
        defer { inFlight = nil }
        return await task.value
    }

    private func send(_ current: ReleaseVersion) async -> UpdateCheckOutcome {
        let outcome = UpdateCheck.outcome(of: await ports.feed.fetch(UpdateCheck.request(appVersion: current)), current: current)
        if case .failed(let failure, _) = outcome { environment.log.log("updates: check failed (\(failure))") }
        // Read again after the wait: a Skip pressed meanwhile stays.
        keep(loaded().after(outcome, at: environment.clock.now()))
        return outcome
    }

    /// "Skip": this version and older ones are not told about again.
    public func skip(_ version: ReleaseVersion) {
        var next = loaded()
        next.skipped = max(next.skipped ?? version, version)
        keep(next)
    }

    /// Downloads, verifies and stages `release`; the installed app is not touched.
    public func prepare(_ release: LatestRelease, package: UpdatePackage, bundlePath: String,
                        progress: @Sendable (UpdateStage) async -> Void) async -> Result<PreparedUpdate, SelfUpdateFailure> {
        guard let current else { return .failure(.place(.notAnApp)) }
        let preparer = SelfUpdatePreparer(ports: ports, processes: environment.processes, current: current)
        return await preparer.prepare(release, package: package, bundlePath: bundlePath, progress: progress)
    }

    /// Writes down the version, then starts the waiter for the process
    /// `pid`. When either fails the stage is removed, the record is as it
    /// was, and the app must not quit.
    public func handOver(_ update: PreparedUpdate, waitingFor pid: Int32) -> Result<Void, SelfUpdateFailure> {
        let before = loaded()
        var next = before
        next.installing = update.version
        do {
            try store.write(next)
        } catch {
            discard(update)
            return .failure(.record(String(describing: error)))
        }
        record = next
        switch ports.launcher.launch(UpdateSwap.shell, UpdateSwap.arguments(update, waitingFor: pid)) {
        case .success:
            return .success(())
        case .failure(let failure):
            keep(before)
            discard(update)
            return .failure(.waiter(failure.reason))
        }
    }

    /// A staged update that will not be handed over.
    public func discard(_ update: PreparedUpdate) {
        ports.files.remove(update.stage)
    }
}

/// `UpdateRecord` as `updates.json` in the state folder. Values the app
/// would not have written (a version that does not read, a page that fails
/// `UpdateCheck.releasePage`) read as absent, field by field.
struct UpdateRecordStore {
    let environment: Environment

    var path: String { environment.stateDirectory + "/updates.json" }

    private struct Stored: Codable {
        var lastChecked: Date?
        var lastFailed: Date?
        var failures: Int?
        var notBefore: Date?
        var latest: StoredRelease?
        var skipped: String?
        var installing: String?
    }

    private struct StoredRelease: Codable {
        var version: String
        var tag: String
        var page: String
        /// The two chosen assets, read back through `UpdatePackage.select`.
        var assets: [ReleaseAsset]?
    }

    /// Each field on its own: one that does not read leaves the rest.
    private struct Lenient: Decodable {
        var stored = Stored()

        enum Keys: String, CodingKey {
            case lastChecked, lastFailed, failures, notBefore, latest, skipped, installing
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            stored.lastChecked = try? container.decodeIfPresent(Date.self, forKey: .lastChecked)
            stored.lastFailed = try? container.decodeIfPresent(Date.self, forKey: .lastFailed)
            stored.failures = try? container.decodeIfPresent(Int.self, forKey: .failures)
            stored.notBefore = try? container.decodeIfPresent(Date.self, forKey: .notBefore)
            stored.latest = try? container.decodeIfPresent(StoredRelease.self, forKey: .latest)
            stored.skipped = try? container.decodeIfPresent(String.self, forKey: .skipped)
            stored.installing = try? container.decodeIfPresent(String.self, forKey: .installing)
        }
    }

    /// No file, or one that does not read, is an empty record.
    func load() -> UpdateRecord {
        guard let data = try? environment.files.contents(atPath: path) else { return UpdateRecord() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let stored = (try? decoder.decode(Lenient.self, from: data))?.stored else { return UpdateRecord() }
        let lastFailed = stored.lastFailed
        return UpdateRecord(
            lastChecked: stored.lastChecked,
            lastFailed: lastFailed,
            // A failure time with no readable count was still one failure.
            failures: lastFailed == nil ? 0 : max(1, stored.failures ?? 1),
            notBefore: lastFailed == nil ? nil : stored.notBefore,
            latest: stored.latest.flatMap(Self.release),
            skipped: stored.skipped.flatMap(ReleaseVersion.init(bundleVersion:)),
            installing: stored.installing.flatMap(ReleaseVersion.init(bundleVersion:))
        )
    }

    private static func release(_ stored: StoredRelease) -> LatestRelease? {
        guard let version = ReleaseVersion(bundleVersion: stored.version), ReleaseVersion(tag: stored.tag) == version,
              let page = UpdateCheck.releasePage(stored.page) else { return nil }
        let package = stored.assets.flatMap { try? UpdatePackage.select($0, tag: stored.tag).get() }
        return LatestRelease(version: version, tag: stored.tag, page: page, package: package)
    }

    func write(_ record: UpdateRecord) throws {
        let stored = Stored(
            lastChecked: record.lastChecked, lastFailed: record.lastFailed, failures: record.failures > 0 ? record.failures : nil,
            notBefore: record.notBefore,
            latest: record.latest.map { StoredRelease(version: $0.version.description, tag: $0.tag, page: $0.page.absoluteString, assets: $0.package?.assets) },
            skipped: record.skipped?.description, installing: record.installing?.description
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try environment.files.createDirectory(atPath: environment.stateDirectory)
        try environment.files.writeAtomically(encoder.encode(stored), toPath: path)
    }

    /// As `write`; a failure is logged and the record lives on in memory.
    func save(_ record: UpdateRecord) {
        do { try write(record) } catch { environment.log.log("updates: could not save \(path): \(error)") }
    }
}
