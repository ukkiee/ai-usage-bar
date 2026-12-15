import Foundation

/// The rules every Provider's answer passes through before it becomes a Usage
/// Reading, and how a stored Reading ages. A bad value stopped here never reaches
/// the screen or the disk.
public enum ReadingRules {
    /// A Reset may sit a day behind (so one that just passed survives) up to 30 days
    /// ahead. The range catches both likely unit errors: milliseconds land thousands
    /// of years out, a relative offset taken as a moment lands in 1970.
    static let resetPast: TimeInterval = 86_400
    static let resetFuture: TimeInterval = 30 * 86_400

    /// The used share bounded to 0–100. A clamp is logged: silently bounding would
    /// hide a Provider changing scale.
    static func clampedShare(_ share: Double, window: String, log: any LogSink) -> Double {
        let bounded = min(100, max(0, share))
        if bounded != share {
            log.log("\(window): used share \(share) is outside 0–100, clamped to \(bounded)")
        }
        return bounded
    }

    /// How far a stored Reading's capture moment may sit from now, either way
    /// (the clock can be set back). Further out it was not written by this app.
    static let storedCaptureRange: TimeInterval = 365 * 86_400

    /// A stored Reading as this app writes it: at least one Window (an answer
    /// without any is unreadable, never a Reading), shares on the 0–100 scale,
    /// Resets in the plausibility range of the moment they were captured. One that
    /// is not was edited or damaged, and the whole Reading of that Account is
    /// dropped rather than half trusted.
    static func isSoundStored(_ reading: UsageReading, now: Date) -> Bool {
        guard !reading.windows.isEmpty, abs(reading.capturedAt.timeIntervalSince(now)) <= storedCaptureRange else { return false }
        return reading.windows.allSatisfy { window in
            guard (0...100).contains(window.used) else { return false }
            guard let reset = window.resetsAt else { return true }
            let offset = reset.timeIntervalSince(reading.capturedAt)
            return offset >= -resetPast && offset <= resetFuture
        }
    }

    static func plausibleReset(_ moment: Date?, now: Date, window: String, log: any LogSink) -> Date? {
        guard let moment else { return nil }
        let offset = moment.timeIntervalSince(now)
        guard offset >= -resetPast, offset <= resetFuture else {
            log.log("\(window): reset \(moment) is not a plausible moment, discarded")
            return nil
        }
        return moment
    }

    /// A Window whose new Reset did not survive validation keeps the stored one
    /// under the same identity, as long as that one is still ahead. Used shares
    /// always come from the new answer.
    static func carryForwardResets(_ reading: UsageReading, stored: UsageReading?, now: Date) -> UsageReading {
        guard let stored else { return reading }
        var reading = reading
        for index in reading.windows.indices where reading.windows[index].resetsAt == nil {
            if let kept = stored.window(reading.windows[index].id)?.resetsAt, kept > now {
                reading.windows[index].resetsAt = kept
            }
        }
        return reading
    }

    /// The Reading as it stands at `now`. A Window whose Reset passed since the
    /// Reading was captured is back to zero with no Reset (the next one is unknown).
    /// A Reset that had already passed at capture is left alone: the share was
    /// measured after it, and zeroing it would underreport usage.
    public static func decayed(_ reading: UsageReading, at now: Date) -> UsageReading {
        var reading = reading
        for index in reading.windows.indices {
            if let reset = reading.windows[index].resetsAt, reading.capturedAt < reset, reset <= now {
                reading.windows[index].used = 0
                reading.windows[index].resetsAt = nil
            }
        }
        return reading
    }
}
