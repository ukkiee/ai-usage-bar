import Foundation

/// Where one local Codex login stands against the other Macs' Login Sync files.
public enum LoginSyncStanding: Equatable, Sendable {
    /// No other Mac holds this login.
    case alone
    /// The other Macs named in `macs` hold it and none is ahead; `behind` of
    /// them are behind this Mac and wait for its login.
    case shared(macs: [String], behind: Int)
    /// Another Mac renewed it since: its login is to be taken, and the refresh
    /// token here is spent.
    case behind(macID: String, macName: String)
    /// This Mac and another each renewed it from the same login: the server
    /// refused one of the two, and only a new login (`codex login`) mends it.
    case split
}

/// The decisions of Login Sync (ADR 0006), apart from any file or request.
enum LoginSyncPlan {
    /// Where a login stands, with what an early renewal of it must know of the
    /// other Macs.
    struct Survey: Sendable {
        var standing: LoginSyncStanding
        /// The Mac to take the login from, when this one is behind.
        var source: (record: LoginSyncRecord, entry: LoginSyncEntry)?
        /// Key checks of the other Macs that hold this login (the same head, or
        /// behind this one), by mac id; a nil check is a Mac that uses no key.
        var holderKeys: [String: String?]
        /// Other Macs set to receive a login of this Login Identity, whatever
        /// head they hold, so every Mac reading the same files counts the same Macs.
        var receivers: Set<String>
    }

    /// This Mac as the other Macs' files know it.
    struct ThisMac: Equatable, Sendable {
        var id: String
        /// `LoginSyncKey.check` of this Mac's key; nil when it may use none.
        var keyCheck: String?
    }

    static func standing(of line: LoginLineage.Line, among others: [LoginSyncRecord]) -> (standing: LoginSyncStanding, source: (record: LoginSyncRecord, entry: LoginSyncEntry)?) {
        let survey = survey(of: line, among: others)
        return (survey.standing, survey.source)
    }

    /// A Mac behind on a login takes it from the Mac furthest ahead, the one
    /// whose lineage has the most fingerprints after this head. An entry of
    /// another identity is never matched, even by fingerprint.
    static func survey(of line: LoginLineage.Line, among others: [LoginSyncRecord]) -> Survey {
        var holderKeys: [String: String?] = [:]
        var holderNames: [String: String] = [:]
        var behindMe: Set<String> = []
        var receivers: Set<String> = []
        var ahead: (record: LoginSyncRecord, entry: LoginSyncEntry, distance: Int)?
        var split = false
        let mine = Set(line.lineage + [line.head])
        for record in others {
            for entry in record.logins where entry.identity == line.identity {
                if entry.receives { receivers.insert(record.macID) }
                if entry.head == line.head {
                    // updateValue keeps a nil check as a holder; `= nil` would remove the entry.
                    holderKeys.updateValue(record.keyCheck, forKey: record.macID)
                    holderNames[record.macID] = record.macName
                } else if let index = entry.lineage.firstIndex(of: line.head) {
                    let distance = entry.lineage.count - index
                    if distance > ahead?.distance ?? 0 { ahead = (record, entry, distance) }
                } else if line.lineage.contains(entry.head) {
                    holderKeys.updateValue(record.keyCheck, forKey: record.macID)
                    holderNames[record.macID] = record.macName
                    behindMe.insert(record.macID)
                } else if !mine.isDisjoint(with: entry.lineage) {
                    split = true
                }
            }
        }
        let standing: LoginSyncStanding
        var source: (record: LoginSyncRecord, entry: LoginSyncEntry)?
        if let ahead {
            standing = .behind(macID: ahead.record.macID, macName: ahead.record.macName)
            source = (ahead.record, ahead.entry)
        } else if split {
            standing = .split
        } else if !holderKeys.isEmpty {
            standing = .shared(macs: holderNames.values.sorted(), behind: behindMe.count)
        } else {
            standing = .alone
        }
        return Survey(standing: standing, source: source, holderKeys: holderKeys, receivers: receivers)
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
    /// Copies of one login expire at the same moment, so Macs set to receive it
    /// take turns, in mac id order, the first opening at `receiverMargin`. A Mac
    /// renews only in the first half of its turn: the second half leaves a login
    /// renewed at the last moment time to reach the next Mac (a round or two,
    /// iCloud's delay, and the next Mac's quiet hour after a wake) before that
    /// Mac's turn opens. A turn that would not end half a turn before expiry is
    /// not given, and that Mac does not renew early.
    static let receiverTurn: TimeInterval = 12 * 60 * 60

    /// How long before its expiry the app renews this login itself; nil: never.
    /// `expiresIn`: what its access token has left now, nil when not known.
    static func refreshMargin(_ survey: Survey, mac: ThisMac, receives: Bool, settled: Bool, expiresIn: TimeInterval?) -> TimeInterval? {
        switch survey.standing {
        case .alone:
            return CodexTokenRefresh.margin
        case .behind, .split:
            return nil
        case .shared:
            guard settled else { return notEarly(receives: receives) }
            // A Mac with another key, or none, cannot open the login renewed
            // here. Renewed early, it is left behind for days, and its Codex
            // presents the spent token at its own five minutes. Without a key
            // of its own this Mac hands the renewed login to no one.
            guard let mine = mac.keyCheck, survey.holderKeys.values.allSatisfy({ $0 == mine }) else { return notEarly(receives: receives) }
            guard receives else { return sourceMargin }
            let order = survey.receivers.union([mac.id]).sorted()
            guard let rank = order.firstIndex(of: mac.id), let turn = receiverTurn(rank: rank),
                  let expiresIn, expiresIn > turn.lowerBound else { return nil }
            return turn.upperBound
        }
    }

    /// When the receiver of this rank (0 first) may renew, as time left before
    /// expiry: at `upperBound` or less, while more than `lowerBound` is left.
    /// nil when it gets no turn.
    static func receiverTurn(rank: Int) -> ClosedRange<TimeInterval>? {
        let opens = receiverMargin - Double(rank) * receiverTurn
        guard opens >= receiverTurn else { return nil }
        return (opens - receiverTurn / 2)...opens
    }

    /// The margin when renewing early is not safe or where the login stands is
    /// not known: a source renews as without Login Sync, and a receiver does
    /// not renew, its Codex doing so at its own five minutes.
    static func notEarly(receives: Bool) -> TimeInterval? {
        receives ? nil : CodexTokenRefresh.margin
    }
}
