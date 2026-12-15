import Foundation

/// One row of the token table: a shown Account of this Mac, or a login found
/// only on Other Macs.
struct TokenRowSource: Equatable, Sendable {
    /// The ledger's account key: the Account id, or `mac:` and the login's key
    /// for a login found only on Other Macs.
    var id: String
    var name: String
    /// The Mac a login found only on Other Macs comes from.
    var otherMac: String?
}

/// Adds the Other Macs' Mac Ledgers to this Mac's token ledger (Mac Totals,
/// ADR 0005), for the token table and the Usage Chart.
enum MacTotalsSum {
    /// `shown` in the user's order; `all` with the Hidden Accounts too.
    /// Without Mac Totals, the ledger as it is and one row per shown Account.
    static func combine(_ ledger: TokenLedger, shown: [AccountSnapshot], all: [AccountSnapshot], macTotals: MacTotalsState?) -> (ledger: TokenLedger, rows: [TokenRowSource]) {
        var rows = shown.map { TokenRowSource(id: $0.id, name: $0.name) }
        let ledgers = (macTotals?.others ?? []).compactMap(\.ledger)
        guard !ledgers.isEmpty else { return (ledger, rows) }

        // A login of this Mac takes its Other Mac tokens on its first shown
        // Account (copies share one login); hidden on every Account here, it hides them.
        var localLogins = Set<String>()
        var shownLogin: [String: String] = [:]
        for account in all {
            if let login = account.loginIdentity { localLogins.insert(login) }
        }
        for account in shown {
            if let login = account.loginIdentity, shownLogin[login] == nil { shownLogin[login] = account.id }
        }

        struct OtherLogin {
            var name: String
            var macs: [String]
            var hiddenEverywhere: Bool
        }
        var combined = ledger
        var otherLogins: [String: OtherLogin] = [:]
        var otherOrder: [String] = []
        for mac in ledgers {
            for account in mac.accounts {
                let key: String
                if let login = account.loginIdentity, localLogins.contains(login) {
                    guard let local = shownLogin[login] else { continue }
                    key = local
                } else {
                    // A login with no identity is never merged: it is one Account of one Mac.
                    key = "mac:" + (account.loginIdentity ?? mac.macID + "/" + account.provider.rawValue + "/" + account.name)
                    if var known = otherLogins[key] {
                        if !known.macs.contains(mac.macName) { known.macs.append(mac.macName) }
                        known.hiddenEverywhere = known.hiddenEverywhere && account.isHidden
                        otherLogins[key] = known
                    } else {
                        otherLogins[key] = OtherLogin(name: account.name, macs: [mac.macName], hiddenEverywhere: account.isHidden)
                        otherOrder.append(key)
                    }
                }
                for row in account.rows {
                    let ledgerKey = LedgerKey(account: key, day: row.day, model: row.model, speed: row.speed, inferenceGeo: row.inferenceGeo)
                    combined.rows[ledgerKey] = (combined.rows[ledgerKey] ?? .zero) + row.counts
                }
            }
        }
        for key in otherOrder {
            guard let login = otherLogins[key], !login.hiddenEverywhere else { continue }
            let more = login.macs.count - 1
            let from = more == 0 ? login.macs[0] : login.macs[0] + localized(" 외 \(more)대", en: " + \(more) more")
            rows.append(TokenRowSource(id: key, name: login.name, otherMac: from))
        }
        return (combined, rows)
    }

    /// Every model the Other Macs used, so the price table is fetched for them too.
    static func models(_ macTotals: MacTotalsState?) -> Set<String> {
        Set((macTotals?.others ?? []).compactMap(\.ledger).flatMap { $0.accounts.flatMap { $0.rows.map(\.model) } })
    }
}

/// The line under the token table and chart while Mac Totals is on: which Macs
/// are added and how old each one's values are, or why none are.
public struct PanelMacTotalsLine: Equatable, Sendable {
    public static var title: String { localized("iCloud 동기화", en: "iCloud Sync") }

    /// "iCloud Sync · MacBook Air 4m ago · Mac mini 2d ago"
    public var text: String
    /// A Mac's values could not be read, or this Mac's could not be written:
    /// drawn with the warning colour.
    public var isWarning: Bool

    init(_ state: MacTotalsState, now: Date) {
        var parts: [String] = []
        var warning = false
        switch state.status {
        case .checking:
            parts = [localized("확인 중…", en: "Checking…")]
        case .iCloudDriveOff:
            parts = [localized("iCloud Drive가 꺼져 있음", en: "iCloud Drive is off")]
            warning = true
        case .accessDenied:
            parts = [localized("iCloud Drive 접근 거부됨", en: "iCloud Drive access denied")]
            warning = true
        case .noMacID:
            parts = [localized("이 Mac을 알아보지 못함", en: "Couldn't identify this Mac")]
            warning = true
        case .failed:
            parts = [localized("iCloud Drive를 읽지 못함", en: "Couldn't read iCloud Drive")]
            warning = true
        case .ready:
            for other in state.others {
                if let problem = other.problemText {
                    parts.append(other.shownName + " " + problem)
                    warning = true
                } else if let ledger = other.ledger {
                    parts.append(other.shownName + " " + OtherMac.ageText(now.timeIntervalSince(ledger.writtenAt)))
                }
            }
            if parts.isEmpty { parts = [localized("다른 Mac 없음", en: "No other Macs")] }
            if state.writeFailed {
                parts.append(localized("이 Mac 값을 올리지 못함", en: "Couldn't upload this Mac's values"))
                warning = true
            }
        }
        text = ([Self.title] + parts).joined(separator: " · ")
        isWarning = warning
    }
}

/// How an Other Mac is named on screen, in the panel's line and in settings alike.
extension OtherMac {
    public static var unnamed: String { localized("이름 모를 Mac", en: "Unknown Mac") }

    /// Its own name, or `unnamed` before its file was ever read.
    public var shownName: String { ledger?.macName ?? Self.unnamed }

    /// Why its values are not read now; nil when they are.
    public var problemText: String? {
        switch problem {
        case .notDownloaded: localized("내려받는 중", en: "Downloading")
        case .unreadable: localized("읽지 못함", en: "Unreadable")
        case .newerFormat: localized("앱 업데이트 필요", en: "App update needed")
        case nil: nil
        }
    }

    /// "just now" under a minute, else "4m ago". Another Mac's clock may run
    /// ahead of this one's, which gives a negative age: also "just now".
    static func ageText(_ age: TimeInterval) -> String {
        age < 60 ? localized("방금", en: "just now") : ResetFormat.age(age)
    }
}
