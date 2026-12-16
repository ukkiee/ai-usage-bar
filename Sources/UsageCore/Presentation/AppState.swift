import Foundation
import Observation

/// The latest snapshot and settings, observed by the menu-bar item and the
/// panel's screens.
@MainActor
@Observable
public final class AppState {
    /// Until the engine's first search for Accounts ends, no Accounts does not
    /// mean none were found.
    public var snapshot = Snapshot(isFindingAccounts: true)
    /// As last saved through `SettingsStore.update`.
    public var settings = AppSettings()
    /// The login item as the system reports it.
    public var launchAtLogin = false
    /// The update line's state: the notice, an install under way, a problem.
    public var updates = UpdateStatus()

    public init() {}
}
