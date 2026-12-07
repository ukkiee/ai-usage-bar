/// Names the screens show for things the settings and the engine keep under
/// other words (spec 4.15). The saved values and the spoken shares stay as
/// they are: "left"/"used" in the settings file, "72% 남음"/"28% 사용" in
/// VoiceOver names.
extension UsageShown {
    /// The pick's name in the "사용량 표시" menu.
    public var menuName: String {
        switch self {
        case .left: "남은 양"
        case .used: "사용한 양"
        }
    }
}

extension PanelResetCredits {
    /// What the panel calls a Reset Credit (spec 4.15 칩 줄).
    public static let screenTitle = "한도 재설정"

    /// The value at the right end of the line, the chip: "2회 사용 가능", or
    /// "0회" when none is left; empty with no count.
    public static func chipName(count: Int?) -> String {
        guard let count else { return "" }
        return count == 0 ? "0회" : "\(count)회 사용 가능"
    }

    /// "한도 재설정 2회 사용 가능", "한도 재설정 0회 사용 가능"; "한도 재설정"
    /// with no count. VoiceOver reads it for the chip and its popover.
    public static func spokenName(count: Int?) -> String {
        count.map { screenTitle + " \($0)회 사용 가능" } ?? screenTitle
    }
}
