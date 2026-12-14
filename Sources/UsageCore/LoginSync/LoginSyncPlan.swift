import Foundation

/// Where one local Codex login stands against the other Macs' Login Sync files.
public enum LoginSyncStanding: Equatable, Sendable {
    /// No other Mac holds this login.
    case alone
    /// `macs` other Macs hold it and none is ahead; `behind` of them are
    /// behind this Mac and wait for its login.
    case shared(macs: Int, behind: Int)
    /// Another Mac renewed it since: its login is to be taken, and the refresh
    /// token here is spent.
    case behind(macID: String, macName: String)
    /// This Mac and another each renewed it from the same login: the server
    /// refused one of the two, and only a new login (`codex login`) mends it.
    case split
}

/// The decisions of Login Sync (ADR 0006), apart from any file or request.
enum LoginSyncPlan {
    /// A Mac behind on a login takes it from the Mac furthest ahead, the one
    /// whose lineage has the most fingerprints after this head. An entry of
    /// another identity is never matched, even by fingerprint.
    static func standing(of line: LoginLineage.Line, among others: [LoginSyncRecord]) -> (standing: LoginSyncStanding, source: (record: LoginSyncRecord, entry: LoginSyncEntry)?) {
        var peers: Set<String> = []
        var behindMe: Set<String> = []
        var ahead: (record: LoginSyncRecord, entry: LoginSyncEntry, distance: Int)?
        var split = false
        let mine = Set(line.lineage + [line.head])
        for record in others {
            for entry in record.logins where entry.identity == line.identity {
                if entry.head == line.head {
                    peers.insert(record.macID)
                } else if let index = entry.lineage.firstIndex(of: line.head) {
                    let distance = entry.lineage.count - index
                    if distance > ahead?.distance ?? 0 { ahead = (record, entry, distance) }
                } else if line.lineage.contains(entry.head) {
                    peers.insert(record.macID)
                    behindMe.insert(record.macID)
                } else if !mine.isDisjoint(with: entry.lineage) {
                    split = true
                }
            }
        }
        if let ahead { return (.behind(macID: ahead.record.macID, macName: ahead.record.macName), (ahead.record, ahead.entry)) }
        if split { return (.split, nil) }
        if !peers.isEmpty { return (.shared(macs: peers.count, behind: behindMe.count), nil) }
        return (.alone, nil)
    }

    /// A Mac that sees the other Macs' files out of date could renew a login
    /// another Mac renewed already. So a shared login is renewed early only once
    /// this run has gone `settle` without a gap of `gap` between rounds (a
    /// launch or a sleep), and the last pass that read the files is `fresh`.
    static let settle: TimeInterval = 60 * 60
    static let gap: TimeInterval = 15 * 60
    static let fresh: TimeInterval = 15 * 60
    /// How early a shared login is renewed, well before Codex's own five
    /// minutes, so the other Macs take the new one before their Codex would
    /// renew on its own. A Mac that receives the login renews only when the
    /// Mac it comes from has not, being off.
    static let sourceMargin: TimeInterval = 5 * 24 * 60 * 60
    static let receiverMargin: TimeInterval = 2 * 24 * 60 * 60

    /// How long before its expiry the app renews this login itself; nil: never.
    /// `standing` nil: Login Sync is on but where the login stands is not known
    /// (no fresh pass, no lineage); a source then renews as without Login Sync
    /// and a receiver does not renew.
    static func refreshMargin(_ standing: LoginSyncStanding?, receives: Bool, settled: Bool) -> TimeInterval? {
        switch standing {
        case .alone:
            return CodexTokenRefresh.margin
        case .shared:
            guard settled else { return receives ? nil : CodexTokenRefresh.margin }
            return receives ? receiverMargin : sourceMargin
        case .behind, .split:
            return nil
        case nil:
            return receives ? nil : CodexTokenRefresh.margin
        }
    }
}
