import Foundation

/// How close a Reset Credit is to expiring, told in the usage colour steps so
/// a credit and a Window's percent left mean the same thing by the same colour
/// (reset-highlight spec 4.1). The app paints `Palette.text(level, …)`.
public enum ResetCreditStage {
    /// Hours left at which a credit stops being the step before.
    static let orangeFrom: TimeInterval = 72 * 3600
    static let yellowFrom: TimeInterval = 168 * 3600
    static let greenFrom: TimeInterval = 336 * 3600

    /// Under 72 hours red, under 168 orange, under 336 yellow, else green.
    /// A credit that never expires is green; one already past is red (only
    /// Codex lists those, as its server still calls them available).
    public static func level(expiresAt: Date?, now: Date) -> UsageLevel {
        guard let expiresAt else { return .green }
        let left = expiresAt.timeIntervalSince(now)
        if left < orangeFrom { return .red }
        if left < yellowFrom { return .orange }
        if left < greenFrom { return .yellow }
        return .green
    }
}
