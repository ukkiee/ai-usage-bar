import Foundation

/// When the engine refreshes: right after launch (once the saved state is
/// restored), every five minutes from that first refresh, right after the Mac
/// wakes, and whenever the
/// user asks (the panel's button and ⌘R call `refreshNow()`). The engine itself
/// makes sure only one refresh runs at a time, and that one asked for while it
/// restores the saved state at launch, or finds the Accounts again after a
/// login, runs once that job ends. Showing a Hidden Account again runs the
/// same refresh from inside the engine (`UsageEngine.settingsChanged()`), so
/// it leaves the slots where they are, as the button does.
public actor RefreshScheduler {
    public static let interval: Double = 5 * 60

    let engine: UsageEngine
    let clock: any WallClock
    private var loop: Task<Void, Never>?
    private let relay: Task<Void, Never>?

    /// `onSnapshot` gets every snapshot the engine moves to, in order, whoever
    /// caused it: a refresh, a change in the settings, a new discovery. It is
    /// the engine's one reader of `changes`.
    public init(engine: UsageEngine, clock: any WallClock, onSnapshot: (@Sendable (Snapshot) -> Void)? = nil) {
        self.engine = engine
        self.clock = clock
        relay = onSnapshot.map { onSnapshot in
            let changes = engine.changes
            return Task {
                for await snapshot in changes { onSnapshot(snapshot) }
            }
        }
    }

    deinit {
        relay?.cancel()
        loop?.cancel()
    }

    /// Refreshes now, then at every `interval` from now, until `stop()`.
    /// The time a refresh takes does not push the next one back; a refresh
    /// that runs past a slot skips it. Other refreshes (the button, a wake)
    /// leave the slots where they are.
    public func start() {
        guard loop == nil else { return }
        let clock = clock
        loop = Task { [weak self] in
            // The monotonic clock: setting the wall clock must not move the slots.
            let origin = clock.uptime()
            _ = await self?.refreshNow()
            while !Task.isCancelled {
                let wait = Self.secondsToNextSlot(elapsed: clock.uptime() - origin)
                do { try await clock.sleep(seconds: wait) } catch { return }
                _ = await self?.refreshNow()
            }
        }
    }

    /// From `elapsed` seconds after the first refresh to the next slot after
    /// it: more than zero and at most one `interval`.
    static func secondsToNextSlot(elapsed: Double) -> Double {
        guard elapsed.isFinite, elapsed >= 0 else { return interval }
        let next = ((elapsed / interval).rounded(.down) + 1) * interval
        return min(max(next - elapsed, 0.001), interval)
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    public func systemDidWake() async {
        _ = await refreshNow()
    }

    /// The manual entry point. While a refresh is already running this returns the
    /// current snapshot without starting another one.
    @discardableResult
    public func refreshNow() async -> Snapshot {
        await engine.refresh()
    }
}
