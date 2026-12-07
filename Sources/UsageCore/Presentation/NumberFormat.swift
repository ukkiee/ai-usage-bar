import Foundation

/// Token counts and API-Equivalent Costs as the panel and chart show them.
/// Built by hand rather than with a NumberFormatter so the text does not follow
/// the user's locale (no decimal commas, no "₩").
public enum NumberFormat {
    private static let units: [(suffix: String, size: Int)] = [("K", 1_000), ("M", 1_000_000), ("B", 1_000_000_000)]

    /// Under 1,000 as is ("812"); above, in K, M or B with one decimal under 100
    /// ("48.2K", "1.2B") and none from 100 up ("312M"). Rounded half away from
    /// zero, and a value that rounds up to 1,000 of a unit moves to the next one.
    public static func tokens(_ count: Int) -> String {
        guard count >= 1_000 else { return String(count) }
        for (index, unit) in units.enumerated() {
            // Divided before rounding, so no count up to Int.max overflows.
            let tenth = unit.size / 10
            let tenths = count / tenth + (count % tenth >= tenth / 2 ? 1 : 0)
            if tenths < 1_000 { return "\(tenths / 10).\(tenths % 10)\(unit.suffix)" }
            let whole = count / unit.size + (count % unit.size >= unit.size / 2 ? 1 : 0)
            if whole < 1_000 || index == units.count - 1 { return grouped(String(whole)) + unit.suffix }
        }
        return String(count)
    }

    /// Cents under $100 ("$18.20"), whole dollars with thousands commas from
    /// there ("$468", "$1,234"), rounded; "+" after a lower bound. Whole dollars
    /// are written from the Double itself, so no amount is too large to show; one
    /// that is no number at all is "–".
    public static func dollars(_ cost: APIEquivalentCost) -> String {
        guard cost.dollars.isFinite else { return "–" }
        let rounded = (cost.dollars * 100).rounded()
        let text: String
        if rounded < 10_000, rounded > -10_000 {
            let cents = Int(rounded)
            text = "$\(cents / 100)." + (cents % 100 < 10 ? "0" : "") + String(cents % 100)
        } else {
            let whole = String(format: "%.0f", abs(cost.dollars.rounded()))
            text = (cost.dollars < 0 ? "$-" : "$") + grouped(whole)
        }
        return cost.isLowerBound ? text + "+" : text
    }

    /// `digits`, a run of decimal digits, with a comma every three from the right.
    private static func grouped(_ digits: String) -> String {
        var digits = digits
        var groups: [String] = []
        while digits.count > 3 {
            groups.insert(String(digits.suffix(3)), at: 0)
            digits.removeLast(3)
        }
        groups.insert(digits, at: 0)
        return groups.joined(separator: ",")
    }
}
