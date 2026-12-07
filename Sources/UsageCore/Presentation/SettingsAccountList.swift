import Foundation

extension SettingsModel {
    /// The settings screen's line in place of an empty account list. Nil while the first
    /// search for Accounts runs: until it ends, an empty list means nothing has
    /// been looked at yet, not that nothing was found.
    public static func emptyListText(_ snapshot: Snapshot) -> String? {
        snapshot.isFindingAccounts || !snapshot.accounts.isEmpty ? nil : noAccounts
    }
}
