import Foundation

/// Which homes may have their login renewed now. A
/// removal closes its home for as long as it runs: a Delegated Refresh or a
/// Codex token refresh that wrote a new login after the sign-out would sign
/// the folder back in. A renewal enters right before it starts anything and
/// leaves once nothing of it can write the login any more, so the sign-out
/// can wait for one already running.
///
/// Keyed by the home as spelled, the way the engine and the removal both name
/// an Account. Process-wide, like `FolderLogins`: the engine and the removal
/// run apart and share nothing else.
public final class RenewalGate: @unchecked Sendable {
    public static let shared = RenewalGate()
    private let lock = NSLock()
    /// Removals running per home; closed while any is.
    private var closed: [String: Int] = [:]
    /// Renewals running per home.
    private var running: [String: Int] = [:]

    /// Closes `home` to new renewals until as many `open` calls as
    /// `close` calls have been made, so a removal and the app around it can
    /// each hold it.
    public func close(_ home: String) {
        lock.withLock { closed[home, default: 0] += 1 }
    }

    public func open(_ home: String) {
        lock.withLock {
            let left = (closed[home] ?? 0) - 1
            closed[home] = left > 0 ? left : nil
        }
    }

    func isClosed(_ home: String) -> Bool {
        lock.withLock { closed[home] != nil }
    }

    /// A renewal of `home` holds a place now (`enter`).
    func isRenewing(_ home: String) -> Bool {
        lock.withLock { running[home] != nil }
    }

    /// Takes a place for a renewal of `home`, or false while it is closed.
    /// Checked and taken at once, so a removal closing it meanwhile either
    /// refuses this renewal or waits for it.
    func enter(_ home: String) -> Bool {
        lock.withLock {
            guard closed[home] == nil else { return false }
            running[home, default: 0] += 1
            return true
        }
    }

    func leave(_ home: String) {
        lock.withLock {
            let left = (running[home] ?? 0) - 1
            running[home] = left > 0 ? left : nil
        }
    }

    /// Waits until no renewal of `home` runs: true once none does, false
    /// when one still runs after `limit` seconds of `clock`'s uptime.
    /// `whileWaiting` runs once, after the wait's start is taken, when a
    /// renewal is found running.
    func waitForRenewals(_ home: String, clock: any WallClock, limit: TimeInterval, whileWaiting: () -> Void = {}) async -> Bool {
        let start = clock.uptime()
        var told = false
        while true {
            if lock.withLock({ running[home] == nil }) { return true }
            if !told {
                told = true
                whileWaiting()
            }
            if clock.uptime() - start >= limit { return false }
            // Polled rather than awaited on the clock: a fake clock moves only
            // when a test moves it, and the renewal may end before that.
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
