import Foundation

/// Token counts in the fields prices apply to. Each field is billed at one rate:
///
/// - Claude: `input` is `input_tokens`, `cacheRead` is `cache_read_input_tokens`,
///   and `cache_creation_input_tokens` is split into 5-minute and 1-hour writes
///   (all 5-minute when a line carries no split).
/// - Codex: `input` is input minus cached input (Codex counts the cache inside
///   `input_tokens`), `cacheRead` the cached input, `cacheWrite5m` its one kind
///   of cache write, `cacheWrite1h` always 0.
///
/// `tokenUsage` is the Token Usage: Claude's four fields added up, Codex's
/// `total_tokens`.
///
/// Adding and taking away stop at the ends of Int instead of overflowing: the
/// counts come from logs anyone can edit, and no number in them may stop the app.
public struct TokenCounts: Equatable, Hashable, Sendable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite5m: Int
    public var cacheWrite1h: Int
    public var tokenUsage: Int

    public static let zero = TokenCounts(input: 0, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: 0)

    public init(input: Int, output: Int, cacheRead: Int, cacheWrite5m: Int, cacheWrite1h: Int, tokenUsage: Int) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.tokenUsage = tokenUsage
    }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: add(lhs.input, rhs.input), output: add(lhs.output, rhs.output), cacheRead: add(lhs.cacheRead, rhs.cacheRead),
            cacheWrite5m: add(lhs.cacheWrite5m, rhs.cacheWrite5m), cacheWrite1h: add(lhs.cacheWrite1h, rhs.cacheWrite1h),
            tokenUsage: add(lhs.tokenUsage, rhs.tokenUsage)
        )
    }

    public static func - (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: subtract(lhs.input, rhs.input), output: subtract(lhs.output, rhs.output), cacheRead: subtract(lhs.cacheRead, rhs.cacheRead),
            cacheWrite5m: subtract(lhs.cacheWrite5m, rhs.cacheWrite5m), cacheWrite1h: subtract(lhs.cacheWrite1h, rhs.cacheWrite1h),
            tokenUsage: subtract(lhs.tokenUsage, rhs.tokenUsage)
        )
    }

    private static func add(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? (b > 0 ? .max : .min) : sum
    }

    private static func subtract(_ a: Int, _ b: Int) -> Int {
        let (difference, overflow) = a.subtractingReportingOverflow(b)
        return overflow ? (b < 0 ? .max : .min) : difference
    }

    public var isZero: Bool { self == .zero }
}

/// A calendar date in the system time zone, the unit the ledger is kept in.
public struct LedgerDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(_ date: Date, timeZone: TimeZone) {
        let parts = Self.calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    /// The day `count` calendar days later (earlier when negative).
    public func adding(days count: Int) -> LedgerDay {
        let calendar = Self.calendar(TimeZone(identifier: "UTC")!)
        let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        return LedgerDay(calendar.date(byAdding: .day, value: count, to: noon)!, timeZone: calendar.timeZone)
    }

    public static func < (lhs: LedgerDay, rhs: LedgerDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

/// The ledger's grain: one Account's tokens for one model on one day.
public struct LedgerKey: Hashable, Sendable {
    /// The Account id (its home folder as written).
    public var account: String
    public var day: LedgerDay
    public var model: String
    /// Claude's `usage.speed` ("standard", "fast"); nil for Codex and lines without it.
    public var speed: String?
    /// Claude's `usage.inference_geo` ("global", "us"); nil for Codex and lines without it.
    public var inferenceGeo: String?

    public init(account: String, day: LedgerDay, model: String, speed: String? = nil, inferenceGeo: String? = nil) {
        self.account = account
        self.day = day
        self.model = model
        self.speed = speed
        self.inferenceGeo = inferenceGeo
    }
}

/// Today from local midnight, or the last 7 or 30 calendar days including today.
public enum TokenPeriod: CaseIterable, Sendable {
    case today
    case last7Days
    case last30Days

    public var days: Int {
        switch self {
        case .today: 1
        case .last7Days: 7
        case .last30Days: 30
        }
    }

    public func contains(_ day: LedgerDay, today: LedgerDay) -> Bool {
        day <= today && day >= today.adding(days: -(days - 1))
    }
}

/// Token counts by (Account, date, model) from this Mac's Claude and Codex logs,
/// for the last 31 dates. Held in memory only; every launch reads the logs again.
public struct TokenLedger: Equatable, Sendable {
    /// The date the periods count back from, in the system time zone.
    public var today: LedgerDay
    public var rows: [LedgerKey: TokenCounts]

    /// Dates the ledger keeps: today and the 30 before it. The 31st date back
    /// lies outside every period but is kept until the day turns.
    public static let keptDays = 31

    public init(today: LedgerDay, rows: [LedgerKey: TokenCounts] = [:]) {
        self.today = today
        self.rows = rows
    }

    /// One Account's tokens in `period`, by model.
    public func usageByModel(account: String, period: TokenPeriod) -> [String: TokenCounts] {
        var models: [String: TokenCounts] = [:]
        for (key, counts) in rows where key.account == account && period.contains(key.day, today: today) {
            models[key.model, default: .zero] = models[key.model, default: .zero] + counts
        }
        return models
    }

    /// One Account's tokens in `period`, every model together.
    public func usage(account: String, period: TokenPeriod) -> TokenCounts {
        usageByModel(account: account, period: period).values.reduce(.zero, +)
    }

    /// The dates that have any tokens for `account`, oldest first.
    public func days(account: String) -> [LedgerDay] {
        Set(rows.keys.filter { $0.account == account }.map(\.day)).sorted()
    }
}
