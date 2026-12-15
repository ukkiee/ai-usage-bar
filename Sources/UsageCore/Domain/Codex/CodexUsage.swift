import Foundation

extension UsageWindow {
    /// A Window no fixed name exists for, known by its length in seconds. Codex
    /// names its Windows by length only, so the length is the identity.
    public static func lengthID(_ seconds: Int) -> String { lengthPrefix + "\(seconds)" }

    /// The length a `lengthID` names; nil for any other id.
    public static func length(ofID id: String) -> WindowLength? {
        guard id.hasPrefix(lengthPrefix), let seconds = Int(id.dropFirst(lengthPrefix.count)), seconds > 0 else { return nil }
        return WindowLength(seconds: seconds)
    }

    private static let lengthPrefix = "window_length:"
}

/// A Window's length in the one unit its name counts in: whole days, else
/// whole hours, else minutes.
public enum WindowLength: Equatable, Sendable {
    case days(Int)
    case hours(Int)
    case minutes(Int)

    public init(seconds: Int) {
        if seconds % 86_400 == 0 { self = .days(seconds / 86_400) }
        else if seconds % 3_600 == 0 { self = .hours(seconds / 3_600) }
        else { self = .minutes(seconds / 60) }
    }

    /// The name kept in a Usage Reading's `label`, "2일". It is the same in
    /// every language, so a saved reading does not change with the language;
    /// the screens name the Window from its id instead.
    public var storedName: String {
        switch self {
        case .days(let count): "\(count)일"
        case .hours(let count): "\(count)시간"
        case .minutes(let count): "\(count)분"
        }
    }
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
            label = WindowLength(seconds: length).storedName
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
