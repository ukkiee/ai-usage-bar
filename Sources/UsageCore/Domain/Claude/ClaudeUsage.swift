import Foundation

/// Claude's usage endpoint: the request and how its answer becomes a Usage Reading.
enum ClaudeUsage {
    static let url = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let timeout: Double = 15

    static func request(accessToken: String) -> HTTPRequest {
        HTTPRequest(
            url: url,
            headers: [
                "Accept": "application/json",
                "Content-Type": "application/json",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "claude-code/2.1.69",
                "Authorization": "Bearer \(accessToken)",
            ],
            timeout: timeout
        )
    }

    enum Parsed: Equatable {
        case reading(UsageReading)
        /// The answer cannot be trusted; the previous reading stays.
        case unreadable(String)
    }

    static func parse(_ data: Data, plan: String, now: Date, log: any LogSink) -> Parsed {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .unreadable("not a JSON object")
        }
        let windows: [UsageWindow]
        if let limits = body["limits"] as? [Any], !limits.isEmpty {
            windows = limitWindows(limits, now: now, log: log)
        } else if let legacy = legacyWindows(body, now: now, log: log) {
            windows = legacy
        } else {
            return .unreadable("legacy share off the 0–100 scale")
        }
        if windows.isEmpty { return .unreadable("no windows") }
        return .reading(UsageReading(provider: .claude, plan: plan, windows: windows, capturedAt: now))
    }

    /// `limits[]` carries Session, Weekly and Model-Scoped Windows alike. A kind we
    /// do not know is left out rather than guessed at. `is_active` is not consulted:
    /// the measured Fable window is inactive at 0% and is still shown.
    private static func limitWindows(_ limits: [Any], now: Date, log: any LogSink) -> [UsageWindow] {
        var windows: [UsageWindow] = []
        for case let limit as [String: Any] in limits {
            var label = ""
            let id: String
            switch limit["kind"] as? String {
            case "session": id = UsageWindow.sessionID
            case "weekly_all": id = UsageWindow.weeklyID
            case "weekly_scoped":
                guard let model = ((limit["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String,
                      !model.isEmpty else { continue }
                label = model
                id = UsageWindow.modelScopedID(model)
            default: continue
            }
            guard let share = number(limit["percent"]) else { continue }
            windows.append(UsageWindow(
                id: id,
                label: label,
                used: ReadingRules.clampedShare(share, window: id, log: log),
                resetsAt: reset(limit["resets_at"], now: now, window: id, log: log)
            ))
        }
        return windows
    }

    /// The older `five_hour`/`seven_day` fields, for an answer without `limits[]`.
    /// `utilization` is read on the 0–100 scale of `percent` (a live answer carried
    /// both for the same Window). A value outside 0–100 says that no longer holds,
    /// so nothing is published (nil) and the previous Reading stands: clamping it
    /// would state a number we have no reason to believe.
    private static func legacyWindows(_ body: [String: Any], now: Date, log: any LogSink) -> [UsageWindow]? {
        var windows: [UsageWindow] = []
        for (field, id) in [("five_hour", UsageWindow.sessionID), ("seven_day", UsageWindow.weeklyID)] {
            guard let section = body[field] as? [String: Any], let share = number(section["utilization"]) else { continue }
            guard (0...100).contains(share) else {
                log.log("claude: legacy \(field).utilization is \(share), which cannot be a percentage; nothing is published and the previous reading stands")
                return nil
            }
            windows.append(UsageWindow(id: id, used: share, resetsAt: reset(section["resets_at"], now: now, window: id, log: log)))
        }
        return windows
    }

    /// Claude states a Reset as an ISO-8601 moment, with or without fractional seconds.
    private static func reset(_ value: Any?, now: Date, window: String, log: any LogSink) -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        guard let text = value as? String, let moment = isoDate(text) else {
            log.log("\(window): reset \(value) is not a moment we can read, no countdown")
            return nil
        }
        return ReadingRules.plausibleReset(moment, now: now, window: window, log: log)
    }

    static func isoDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }

    /// A finite JSON number. JSONSerialization hands booleans over as NSNumber too.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A JSON number that is a whole number an Int holds exactly. A fraction or a
    /// size beyond Int is nil, never a conversion that could stop the app. A
    /// number written as an integer is taken as one: past 2^53 a Double would
    /// round it to a neighbour. A number written with a decimal point or an
    /// exponent that JSONSerialization kept as a Double is taken only below
    /// 2^52, where a Double still holds a half: past it the digits that would
    /// say whether it is whole are gone. To judge those from the digits, read
    /// the field with `integer(_: Decimal)`.
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        switch UInt8(bitPattern: number.objCType.pointee) {
        case UInt8(ascii: "c"), UInt8(ascii: "s"), UInt8(ascii: "i"), UInt8(ascii: "l"), UInt8(ascii: "q"):
            return Int(exactly: number.int64Value)
        case UInt8(ascii: "C"), UInt8(ascii: "S"), UInt8(ascii: "I"), UInt8(ascii: "L"), UInt8(ascii: "Q"):
            return Int(exactly: number.uint64Value)
        default:
            if let decimal = number as? NSDecimalNumber { return integer(decimal.decimalValue) }
            guard let double = self.number(value), abs(double) < 0x1p52 else { return nil }
            return Int(exactly: double)
        }
    }

    /// A number read from its digits that is a whole number an Int holds.
    static func integer(_ decimal: Decimal) -> Int? {
        guard decimal.isFinite, decimal >= Decimal(Int.min), decimal <= Decimal(Int.max) else { return nil }
        var value = decimal
        var whole = Decimal()
        NSDecimalRound(&whole, &value, 0, .plain)
        guard whole == decimal else { return nil }
        return Int(exactly: NSDecimalNumber(decimal: whole).int64Value)
    }
}
