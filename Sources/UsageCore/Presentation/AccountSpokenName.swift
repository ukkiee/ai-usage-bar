import Foundation

/// The name VoiceOver gives an Account's controls. Two Accounts may wear one
/// name (spec 4.9 lets the user type any); only then does each add its folder,
/// "work (~/.claude-work)", so every switch and button names one Account.
enum AccountSpokenName {
    /// By Account id. Names are compared as VoiceOver reads them, ignoring case
    /// the way Foundation's case-insensitive compare does: "Straße" and
    /// "STRASSE" are one name, which `lowercased()` would keep apart.
    static func names(_ accounts: [AccountSnapshot], homeDirectory: String) -> [String: String] {
        var counts: [String: Int] = [:]
        for account in accounts { counts[folded(account.name), default: 0] += 1 }
        var names: [String: String] = [:]
        for account in accounts where names[account.id] == nil {
            let shared = counts[folded(account.name), default: 0] > 1
            names[account.id] = shared ? account.name + " (" + folder(account.home, homeDirectory: homeDirectory) + ")" : account.name
        }
        return names
    }

    static func folded(_ name: String) -> String {
        name.folding(options: .caseInsensitive, locale: nil)
    }

    /// "~/.claude-work" under the home folder, the whole path elsewhere.
    static func folder(_ home: String, homeDirectory: String) -> String {
        !homeDirectory.isEmpty && home.hasPrefix(homeDirectory + "/") ? "~" + home.dropFirst(homeDirectory.count) : home
    }
}

/// Token counts stop at Int.max (`TokenLedger`); a sum over Accounts or models
/// stops there too instead of trapping.
enum TokenSum {
    static func saturating(_ counts: [Int]) -> Int {
        counts.reduce(0) { total, count in
            let (sum, overflow) = total.addingReportingOverflow(count)
            return overflow ? (count < 0 ? Int.min : Int.max) : sum
        }
    }
}
