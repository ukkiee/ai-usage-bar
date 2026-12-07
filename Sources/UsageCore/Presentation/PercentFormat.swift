import Foundation

public enum PercentFormat {
    /// The whole percent left, rounded down so a Window is never shown with more
    /// left than it has (used 0.4 → 99).
    public static func left(used: Double) -> Int {
        Int((100 - used).rounded(.down))
    }

    /// The whole percent `usageShown` asks for. The share used is taken from the
    /// share left, so the two always add up to 100 (used 27.4 → 72 left, 28 used).
    public static func shown(used: Double, as usageShown: UsageShown) -> Int {
        let left = left(used: used)
        return usageShown == .left ? left : 100 - left
    }
}
