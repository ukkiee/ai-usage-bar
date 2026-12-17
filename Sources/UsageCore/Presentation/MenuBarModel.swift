import Foundation

/// What the Menu-Bar Item shows. The app draws it and computes nothing.
public struct MenuBarModel: Equatable, Sendable {
    public var items: [MenuBarEntry]

    /// With no Account to show (none found, or all hidden), the item is the app icon alone.
    public var showsAppIcon: Bool { items.isEmpty }
    /// The update badge on the app icon or on the first logo, never on text
    /// (`UpdateStatus.tellsOfNewVersion`).
    public var showsUpdateBadge: Bool

    /// Every Account that is not hidden, in the snapshot's order (the user's).
    /// `usageShown` is the user's "Show usage as" (`PanelDisplay.usageShown`).
    public init(snapshot: Snapshot, now: Date, usageShown: UsageShown = .left, updates: UpdateStatus = UpdateStatus()) {
        items = snapshot.accounts.filter { !$0.isHidden }.map { MenuBarEntry(account: $0, now: now, usageShown: usageShown) }
        showsUpdateBadge = updates.tellsOfNewVersion
    }
}

public struct MenuBarEntry: Equatable, Sendable, Identifiable {
    public var id: String { accountID }
    public var accountID: String
    public var provider: Provider
    /// One capital letter drawn on the logo, or nil for the logo alone.
    public var badge: String?
    /// The Weekly share left ("72%") or used ("28%") as the user picked, "~72%"
    /// when stale, "72%" in grey for an expired login, "–" with no Weekly
    /// Window or before the first reading.
    public var text: String
    public var tone: MenuBarTone

    /// The colour step always follows the share left, whichever share is shown.
    init(account: AccountSnapshot, now: Date, usageShown: UsageShown) {
        accountID = account.id
        provider = account.provider
        badge = account.badge
        guard let reading = account.reading,
              let weekly = ReadingRules.decayed(reading, at: now).window(UsageWindow.weeklyID) else {
            text = "–"
            tone = .neutral
            return
        }
        let left = PercentFormat.left(used: weekly.used)
        let shown = PercentFormat.shown(used: weekly.used, as: usageShown)
        if account.problem == .loginExpired {
            // Grey alone, at once and with no "~": the panel's warning line says
            // the login expired, and a "~" would only say the value is old.
            text = "\(shown)%"
            tone = .stale
        } else if account.isStale(at: now) {
            text = "~\(shown)%"
            tone = .stale
        } else {
            text = "\(shown)%"
            tone = .level(UsageLevel(left: left))
        }
    }
}

public enum MenuBarTone: Equatable, Sendable {
    case level(UsageLevel)
    /// Grey, for a Stale Reading or an expired login.
    case stale
    /// No colour: nothing to rate yet.
    case neutral
}
