import Foundation

/// How the Usage Panel writes moments: a Window's Reset, and how old a value is.
public enum ResetFormat {
    /// Blank when the Reset is unknown. `.automatic` counts the Session Window
    /// down ("2시간 10분 후", "38분 후", "곧"): every other Window resets days
    /// away, so it shows the local weekday and time ("월 03:59").
    /// `.timeLeft` counts every Window down, in days and hours past a day
    /// ("5일 18시간 후"); `.clockTime` gives every Window its local time,
    /// "오늘 11:10" when that is today.
    public static func text(for window: UsageWindow, now: Date, timeZone: TimeZone, style: ResetTimes = .automatic) -> String {
        guard let reset = window.resetsAt else { return "" }
        switch style {
        case .automatic:
            return window.id == UsageWindow.sessionID ? timeLeft(until: reset, now: now) : weekdayAndTime(reset, timeZone: timeZone)
        case .timeLeft:
            return daysLeft(until: reset, now: now) ?? timeLeft(until: reset, now: now)
        case .clockTime:
            return clockTime(reset, now: now, timeZone: timeZone)
        }
    }

    /// Whole minutes, rounded down, so the countdown never promises a Reset
    /// earlier than it comes.
    static func timeLeft(until reset: Date, now: Date) -> String {
        let minutes = Int(reset.timeIntervalSince(now) / 60)
        if minutes < 1 { return "곧" }
        if minutes < 60 { return "\(minutes)분 후" }
        let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
        return rest == 0 ? "\(hours)시간 후" : "\(hours)시간 \(rest)분 후"
    }

    /// "3일 4시간 후" a day or more away, rounded down; nil under a day.
    static func daysLeft(until reset: Date, now: Date) -> String? {
        let hours = Int(reset.timeIntervalSince(now) / 3600)
        guard hours >= 24 else { return nil }
        let (days, rest) = hours.quotientAndRemainder(dividingBy: 24)
        return rest == 0 ? "\(days)일 후" : "\(days)일 \(rest)시간 후"
    }

    static let weekdays = ["일", "월", "화", "수", "목", "금", "토"]

    static func weekdayAndTime(_ moment: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: moment)
        let weekday = weekdays[(parts.weekday ?? 1) - 1]
        return weekday + " " + String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "오늘 15:30" on the local date of `now`, "월 03:59" on any other.
    static func clockTime(_ moment: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard calendar.isDate(moment, inSameDayAs: now) else { return weekdayAndTime(moment, timeZone: timeZone) }
        let parts = calendar.dateComponents([.hour, .minute], from: moment)
        return "오늘 " + String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "17분 전", "2시간 전", "3일 전", rounded down in the largest whole unit.
    /// Never below one minute: callers say "방금" themselves where that fits.
    public static func age(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int(interval / 60))
        if minutes < 60 { return "\(minutes)분 전" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)시간 전" }
        return "\(hours / 24)일 전"
    }
}
