import Foundation

/// How the Usage Panel writes moments: a Window's Reset, and how old a value is.
/// English counts are short on screen ("in 2h 10m") and spelled out for
/// VoiceOver (`spoken`, "in 2 hours 10 minutes"), which would read "h" as a
/// letter; Korean reads the same either way.
public enum ResetFormat {
    /// Blank when the Reset is unknown. `.automatic` counts the Session Window
    /// down ("in 2h 10m", "in 38m", "soon"): every other Window resets days
    /// away, so it shows the local weekday and time ("Mon 03:59").
    /// `.timeLeft` counts every Window down, in days and hours past a day
    /// ("in 5d 18h"); `.clockTime` gives every Window its local time,
    /// "Today 11:10" when that is today.
    public static func text(for window: UsageWindow, now: Date, timeZone: TimeZone, style: ResetTimes = .automatic, spoken: Bool = false) -> String {
        guard let reset = window.resetsAt else { return "" }
        switch style {
        case .automatic:
            return window.id == UsageWindow.sessionID ? timeLeft(until: reset, now: now, spoken: spoken) : weekdayAndTime(reset, timeZone: timeZone)
        case .timeLeft:
            return daysLeft(until: reset, now: now, spoken: spoken) ?? timeLeft(until: reset, now: now, spoken: spoken)
        case .clockTime:
            return clockTime(reset, now: now, timeZone: timeZone)
        }
    }

    /// Whole minutes, rounded down, so the countdown never promises a Reset
    /// earlier than it comes.
    static func timeLeft(until reset: Date, now: Date, spoken: Bool = false) -> String {
        let minutes = Int(reset.timeIntervalSince(now) / 60)
        if minutes < 1 { return localized("곧", en: "soon") }
        let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
        switch AppLanguage.current {
        case .korean:
            if hours == 0 { return "\(minutes)분 후" }
            return rest == 0 ? "\(hours)시간 후" : "\(hours)시간 \(rest)분 후"
        case .english:
            return "in " + englishUnits(hours == 0 ? [(minutes, .minute)] : [(hours, .hour), (rest, .minute)], spoken: spoken)
        }
    }

    /// "in 3d 4h" a day or more away, rounded down; nil under a day.
    static func daysLeft(until reset: Date, now: Date, spoken: Bool = false) -> String? {
        let hours = Int(reset.timeIntervalSince(now) / 3600)
        guard hours >= 24 else { return nil }
        let (days, rest) = hours.quotientAndRemainder(dividingBy: 24)
        switch AppLanguage.current {
        case .korean: return rest == 0 ? "\(days)일 후" : "\(days)일 \(rest)시간 후"
        case .english: return "in " + englishUnits([(days, .day), (rest, .hour)], spoken: spoken)
        }
    }

    /// Sunday first, as `Calendar` numbers weekdays from 1.
    static func weekdayName(_ weekday: Int) -> String {
        let names = switch AppLanguage.current {
        case .korean: ["일", "월", "화", "수", "목", "금", "토"]
        case .english: ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        }
        return names[weekday - 1]
    }

    /// "Jan" … "Dec", for months numbered from 1.
    static func monthName(_ month: Int) -> String {
        ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][month - 1]
    }

    static func weekdayAndTime(_ moment: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: moment)
        return weekdayName(parts.weekday ?? 1) + " " + String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "Today 15:30" on the local date of `now`, "Mon 03:59" on any other.
    static func clockTime(_ moment: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard calendar.isDate(moment, inSameDayAs: now) else { return weekdayAndTime(moment, timeZone: timeZone) }
        let parts = calendar.dateComponents([.hour, .minute], from: moment)
        return localized("오늘 ", en: "Today ") + String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "17m ago", "2h ago", "3d ago", rounded down in the largest whole unit.
    /// Never below one minute: callers say "just now" themselves where that fits.
    public static func age(_ interval: TimeInterval, spoken: Bool = false) -> String {
        let minutes = max(1, Int(interval / 60))
        let hours = minutes / 60
        switch AppLanguage.current {
        case .korean:
            if minutes < 60 { return "\(minutes)분 전" }
            if hours < 24 { return "\(hours)시간 전" }
            return "\(hours / 24)일 전"
        case .english:
            let count: (Int, TimeUnit) = minutes < 60 ? (minutes, .minute) : hours < 24 ? (hours, .hour) : (hours / 24, .day)
            return englishUnits([count], spoken: spoken) + " ago"
        }
    }

    enum TimeUnit {
        case month, day, hour, minute
    }

    /// "2h 10m", or "2 hours 10 minutes" for VoiceOver. Counts of zero after
    /// the first are left out, so "2h" rather than "2h 0m".
    static func englishUnits(_ counts: [(Int, TimeUnit)], spoken: Bool) -> String {
        counts.enumerated().filter { $0.offset == 0 || $0.element.0 != 0 }.map { _, part in
            let (count, unit) = part
            guard spoken else {
                let short = switch unit {
                case .month: "mo"
                case .day: "d"
                case .hour: "h"
                case .minute: "m"
                }
                return "\(count)\(short)"
            }
            let word = switch unit {
            case .month: "month"
            case .day: "day"
            case .hour: "hour"
            case .minute: "minute"
            }
            return "\(count) " + (count == 1 ? word : word + "s")
        }.joined(separator: " ")
    }
}
