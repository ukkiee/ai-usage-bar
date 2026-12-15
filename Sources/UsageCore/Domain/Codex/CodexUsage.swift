import Foundation

extension UsageWindow {
    /// A Window no fixed name exists for, known by its length in seconds. Codex
    /// names its Windows by length only, so the length is the identity.
    public static func lengthID(_ seconds: Int) -> String { "window_length:\(seconds)" }
}

/// Codex's usage endpoint: the request and how its answer becomes a Usage Reading.
enum CodexUsage {
    static let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    static let timeout: Double = 15

    static let sessionSeconds = 18_000
    static let weeklySeconds = 604_800

    static let plans = [
        "free": "Free", "plus": "Plus", "pro": "Pro 200", "prolite": "Pro 100",
        "team": "Team", "business": "Business", "enterprise": "Enterprise",
    ]

    static func request(auth: CodexAuth) -> HTTPRequest {
        var headers = ["Authorization": "Bearer \(auth.accessToken)"]
        if let accountID = auth.accountID, !accountID.isEmpty { headers["ChatGPT-Account-Id"] = accountID }
        return HTTPRequest(url: url, headers: headers, timeout: timeout)
    }

    struct Answer: Equatable {
        var reading: UsageReading
        var email: String?
        var resetCredits: Int?
    }

    enum Parsed: Equatable {
        case answer(Answer)
        /// The answer cannot be trusted; the previous reading stays.
        case unreadable(String)
    }

    static func parse(_ data: Data, now: Date, log: any LogSink) -> Parsed {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .unreadable("not a JSON object")
        }
        let rateLimit = body["rate_limit"] as? [String: Any] ?? [:]
        let windows = ["primary_window", "secondary_window"].compactMap { slot in
            (rateLimit[slot] as? [String: Any]).flatMap { window($0, now: now, log: log) }
        }
        if windows.isEmpty { return .unreadable("no windows") }
        return .answer(Answer(
            reading: UsageReading(provider: .codex, plan: plan(body["plan_type"]), windows: windows, capturedAt: now),
            email: (body["email"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            resetCredits: resetCredits(body["rate_limit_reset_credits"], in: data, log: log)
        ))
    }

    /// A count that is not a whole number from zero up draws no credit line, as
    /// if the field were missing; the Windows of the answer still count.
    private static func resetCredits(_ section: Any?, in data: Data, log: any LogSink) -> Int? {
        guard let raw = (section as? [String: Any])?["available_count"], !(raw is NSNull) else { return nil }
        // The count is judged from its digits: JSONSerialization makes a number
        // written with a decimal point a Double, which past 2^53 is a neighbour.
        let digits = (try? JSONDecoder().decode(CreditDigits.self, from: data))?.section?.count
        guard let count = digits.map(ClaudeUsage.integer) ?? ClaudeUsage.integer(raw), count >= 0 else {
            log.log("codex: reset credit count \(raw) is not a count, no credit line")
            return nil
        }
        return count
    }

    /// A Window with no length cannot be told apart from any other, and one with
    /// no share says nothing; either is left out rather than guessed at. So is a
    /// length that is not a whole number of seconds an Int holds.
    private static func window(_ window: [String: Any], now: Date, log: any LogSink) -> UsageWindow? {
        guard let length = ClaudeUsage.integer(window["limit_window_seconds"]), length > 0 else { return nil }
        let id: String
        var label = ""
        switch length {
        case sessionSeconds: id = UsageWindow.sessionID
        case weeklySeconds: id = UsageWindow.weeklyID
        default:
            id = UsageWindow.lengthID(length)
            label = lengthName(length)
        }
        guard let share = ClaudeUsage.number(window["used_percent"]) else { return nil }
        // The Reset is a bare epoch from an undocumented endpoint, carried beside
        // its relative form; it goes through the same check as Claude's.
        let reset = ClaudeUsage.number(window["reset_at"]).map { Date(timeIntervalSince1970: $0) }
        if reset == nil, let raw = window["reset_at"], !(raw is NSNull) {
            log.log("\(id): reset \(raw) is not a moment we can read, no countdown")
        }
        return UsageWindow(
            id: id,
            label: label,
            used: ReadingRules.clampedShare(share, window: id, log: log),
            resetsAt: ReadingRules.plausibleReset(reset, now: now, window: id, log: log)
        )
    }

    /// "2일" for whole days, else "25시간" for whole hours, else minutes.
    static func lengthName(_ seconds: Int) -> String {
        if seconds % 86_400 == 0 { return "\(seconds / 86_400)일" }
        if seconds % 3_600 == 0 { return "\(seconds / 3_600)시간" }
        return "\(seconds / 60)분"
    }

    static func plan(_ value: Any?) -> String {
        guard let type = (value as? String)?.trimmingCharacters(in: .whitespaces), !type.isEmpty else { return "" }
        return plans[type.lowercased()] ?? type.prefix(1).uppercased() + type.dropFirst()
    }
}

/// `rate_limit_reset_credits.available_count` as written.
private struct CreditDigits: Decodable {
    struct Section: Decodable {
        var count: Decimal?
        enum CodingKeys: String, CodingKey { case count = "available_count" }
    }

    var section: Section?
    enum CodingKeys: String, CodingKey { case section = "rate_limit_reset_credits" }
}
