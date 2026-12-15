/// Names the screens show for things the settings and the engine keep under
/// other words. The saved values and the spoken shares stay as they are:
/// "left"/"used" in the settings file, "72% left"/"28% used" in VoiceOver names.
extension UsageShown {
    /// The pick's name in the "Show usage as" menu.
    public var menuName: String {
        switch self {
        case .left: localized("남은 양", en: "Remaining")
        case .used: localized("사용한 양", en: "Used")
        }
    }
}

extension WindowLength {
    /// The Window's name on screen: "2-day", "25-hour", "90-minute".
    public var shownName: String {
        switch AppLanguage.current {
        case .korean: storedName
        case .english:
            switch self {
            case .days(let count): "\(count)-day"
            case .hours(let count): "\(count)-hour"
            case .minutes(let count): "\(count)-minute"
            }
        }
    }
}

extension PanelResetCredits {
    /// What the panel calls a Reset Credit.
    public static var screenTitle: String { localized("한도 재설정", en: "Reset credits") }

    /// The value at the right end of the line, the chip: "2 available", or
    /// "None" when none is left; empty with no count.
    public static func chipName(count: Int?) -> String {
        guard let count else { return "" }
        switch AppLanguage.current {
        case .korean: return count == 0 ? "0회" : "\(count)회 사용 가능"
        case .english: return count == 0 ? "None" : "\(count) available"
        }
    }

    /// "Reset credits, 2 available", "Reset credits, 0 available"; "Reset
    /// credits" with no count. VoiceOver reads it for the chip and its popover.
    public static func spokenName(count: Int?) -> String {
        guard let count else { return screenTitle }
        switch AppLanguage.current {
        case .korean: return screenTitle + " \(count)회 사용 가능"
        case .english: return screenTitle + ", \(count) available"
        }
    }
}
