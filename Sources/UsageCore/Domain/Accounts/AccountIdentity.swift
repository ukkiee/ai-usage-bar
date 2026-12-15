import Foundation

/// What an Account is called and wears: the user's choice where there is one,
/// else the default.
enum AccountIdentity {
    static func snapshot(for found: FoundAccount, settings: AccountSettings?) -> AccountSnapshot {
        var account = AccountSnapshot(provider: found.provider, home: found.home, name: name(found, settings), isDefault: found.isDefault)
        account.badge = badge(found, settings)
        account.isHidden = settings?.isHidden ?? false
        return account
    }

    static func name(_ found: FoundAccount, _ settings: AccountSettings?) -> String {
        let chosen = settings?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return chosen.isEmpty ? found.folderName : chosen
    }

    /// One capital letter. The default comes from the folder name, not the
    /// Account name, so renaming an Account leaves its badge alone. Some letters
    /// capitalise to two ("ß" to "SS"); the first of them is kept, so the
    /// badge drawn and the one compared for the same-badge warning are one letter.
    static func badge(_ found: FoundAccount, _ settings: AccountSettings?) -> String? {
        let letter = settings?.badge ?? defaultBadge(found)
        return letter?.first.flatMap { String($0).uppercased().first }.map(String.init)
    }

    /// None for a Default Account. Otherwise the first letter of what follows the
    /// Provider in the folder name: "claude-sub" wears "S", not "C", since every
    /// Claude Account would otherwise wear the same one.
    static func defaultBadge(_ found: FoundAccount) -> String? {
        guard !found.isDefault else { return nil }
        let prefix = found.provider.rawValue + "-"
        let rest = found.folderName.hasPrefix(prefix) ? found.folderName.dropFirst(prefix.count) : Substring(found.folderName)
        return rest.first.map(String.init)
    }
}
