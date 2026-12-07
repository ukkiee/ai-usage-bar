import Foundation
import Observation
import UsageCore

/// The latest snapshot and settings, observed by the menu-bar item and the
/// panel's screens.
@MainActor
@Observable
final class AppState {
    /// Until the engine's first search for Accounts ends, no Accounts does not
    /// mean none were found.
    var snapshot = Snapshot(isFindingAccounts: true)
    /// As last saved through `SettingsStore.update`.
    var settings = AppSettings()
    /// The login item as the system reports it.
    var launchAtLogin = false
}
