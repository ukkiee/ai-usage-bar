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
    /// This Mac's login went back to one it held before (`LoginLineage.Line.rewound`),
    /// and no other Mac holds a newer one to take: its token is spent.
    case rewound
}

/// The decisions of Login Sync (ADR 0006, ADR 0011), apart from any file or request.
enum LoginSyncPlan {
    /// Where a login stands, with what Sync and an early renewal of it must
    /// know of the other Macs.
    struct Survey: Sendable {
        var standing: LoginSyncStanding
        /// The Macs ahead of this one on it, furthest first: a login sealed for
        /// this Mac's head is taken from the first that has one.
        var ahead: [(record: LoginSyncRecord, entry: LoginSyncEntry)]
        /// The other Macs that hold this login (the same head, or behind this
        /// one), by mac id: whether each knows token-keyed Login Sync.
        var holders: [String: Bool]
        /// When each holder last wrote its file, by mac id.
        var holdersWrittenAt: [String: Date]
        /// Other Macs related to this login, ahead of this one, holding it, or
        /// behind it, by mac id.
        var peers: Set<String>
        /// Other Macs holding a login of this Login Identity, whatever head, so
        /// every Mac reading the same files ranks the same Macs.
        var sameIdentity: Set<String>

        var source: (record: LoginSyncRecord, entry: LoginSyncEntry)? { ahead.first }
    }

    static func standing(of line: LoginLineage.Line, among others: [LoginSyncRecord]) -> (standing: LoginSyncStanding, source: (record: LoginSyncRecord, entry: LoginSyncEntry)?) {
        let survey = survey(of: line, among: others)
        return (survey.standing, survey.source)
    }

    /// How one login in another Mac's file stands to `line`. A Mac can hold
    /// several logins of one Login Identity (two Codex homes), so every reading
    /// of the files looks at each entry through this, never at one entry per Mac.
    enum Relation: Equatable {
        /// Of another Login Identity: never matched, even by fingerprint.
        case otherIdentity
        /// At a head this rewound home moved past (`LoginLineage.Line.movedPast`):
        /// its token is spent, never taken.
        case movedPast
        case same
        /// Ahead of this head by `distance` renewals.
        case ahead(distance: Int)
        /// At a fingerprint of this lineage.
        case behind
        /// Renewed from a login of this lineage that this one was not renewed from.
        case split
        /// Of this Login Identity, with no fingerprint in common.
        case unrelated
    }

    static func relation(of entry: LoginSyncEntry, to line: LoginLineage.Line) -> Relation {
        guard entry.identity == line.identity else { return .otherIdentity }
        if line.movedPast.contains(entry.head) { return .movedPast }
        if entry.head == line.head { return .same }
        if let index = entry.lineage.firstIndex(of: line.head) { return .ahead(distance: entry.lineage.count - index) }
        if line.lineage.contains(entry.head) { return .behind }
        if !Set(line.lineage + [line.head]).isDisjoint(with: entry.lineage) { return .split }
        return .unrelated
    }

    /// A Mac behind on a login takes it from the Mac furthest ahead, the one
    /// whose lineage has the most fingerprints after this head.
    static func survey(of line: LoginLineage.Line, among others: [LoginSyncRecord]) -> Survey {
        var holders: [String: Bool] = [:]
        var holdersWrittenAt: [String: Date] = [:]
        var holderNames: [String: String] = [:]
        var behindMe: Set<String> = []
        var peers: Set<String> = []
        var sameIdentity: Set<String> = []
        var ahead: [(record: LoginSyncRecord, entry: LoginSyncEntry, distance: Int)] = []
        var split = false
        for record in others {
            for entry in record.logins {
                let relation = relation(of: entry, to: line)
                if relation != .otherIdentity { sameIdentity.insert(record.macID) }
                switch relation {
                case .otherIdentity, .movedPast, .unrelated:
                    break
                case .same:
                    holders[record.macID] = record.knowsChain
                    holdersWrittenAt[record.macID] = record.writtenAt
                    holderNames[record.macID] = record.macName
                    peers.insert(record.macID)
                case .ahead(let distance):
                    ahead.append((record, entry, distance))
                    peers.insert(record.macID)
                case .behind:
                    holders[record.macID] = record.knowsChain
                    holdersWrittenAt[record.macID] = record.writtenAt
                    holderNames[record.macID] = record.macName
                    behindMe.insert(record.macID)
                    peers.insert(record.macID)
                case .split:
                    split = true
                }
            }
        }
        ahead.sort { ($0.distance, $1.record.macID) > ($1.distance, $0.record.macID) }
        let standing: LoginSyncStanding
        if let first = ahead.first {
            standing = .behind(macID: first.record.macID, macName: first.record.macName)
        } else if line.rewound {
            standing = .rewound
        } else if split {
            standing = .split
        } else if !holders.isEmpty {
            standing = .shared(macs: holderNames.values.sorted(), behind: behindMe.count)
        } else {
            standing = .alone
        }
        return Survey(standing: standing, ahead: ahead.map { ($0.record, $0.entry) }, holders: holders, holdersWrittenAt: holdersWrittenAt,
                      peers: peers, sameIdentity: sameIdentity)
    }

    /// This Mac's place in mac id order among every Mac holding a login of this
    /// Login Identity (ADR 0011): 0 renews early as the source, the rest take
    /// turns. Every Mac reading the same files counts the same Macs.
    static func rank(_ survey: Survey, macID: String) -> Int {
        survey.sameIdentity.union([macID]).sorted().firstIndex(of: macID) ?? 0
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

    /// What this Mac knows of the consent to Sync (`LoginSyncConsentMark`).
    enum Consent: Equatable, Sendable {
        case on
        /// Taken back, or never given.
        case off
        /// The consent kept here does not read and no file read gives one:
        /// Sync may be on, and this Mac a receiver the source renews for.
        case unknown

        /// From the latest mark seen for a login's Login Identity; `unread`:
        /// the consent kept here does not read (`LoginSyncConsent.merge`).
        init(_ mark: LoginSyncConsentMark?, unread: Bool) {
            if let mark {
                self = mark.on ? .on : .off
            } else {
                self = unread ? .unknown : .off
            }
        }
    }

    /// What an early renewal must know beyond the survey.
    struct Early: Sendable {
        var consent: Consent
        /// The key of this login's token is kept (`LoginKeyRing`): without it a
        /// Mac left behind by this renewal could not open the login sealed for it.
        var keyKept: Bool
        /// This run has gone `settle` without a launch or a sleep.
        var settled: Bool
        /// Macs whose file is in the folder but the last pass could not read as
        /// it is now (not downloaded, from a newer app, does not read), whether
        /// read earlier in this run or never (`LoginSyncState.unread`).
        var unread: Set<String> = []
        /// This login was once seen on another Mac (`LoginLineage.wasShared`).
        var wasShared: Bool
        var now: Date
    }

    /// A login renewed at the end of one window has at least this long to
    /// reach the next Mac before that Mac's window opens.
    static let delivery: TimeInterval = 60 * 60
    /// How old another Mac's file can be when an early renewal acts on it: it
    /// rewrites its file a heartbeat apart, and the read is up to `fresh` old.
    static let oldestFile: TimeInterval = LoginSyncKeeper.heartbeat + fresh
    /// A Mac whose file was written further ahead of this Mac's clock than
    /// this has a clock off by enough to bring two windows closer than
    /// `delivery`. Windows are half a turn apart, and a file `oldestFile` old
    /// hides that much of the offset.
    static let clockSkew: TimeInterval = receiverTurn / 2 - delivery - oldestFile

    /// How long before its expiry the app renews this login itself; nil: never.
    /// `expiresIn`: what its access token has left now, nil when not known.
    static func refreshMargin(_ survey: Survey, macID: String, early: Early, expiresIn: TimeInterval?) -> TimeInterval? {
        let rank = rank(survey, macID: macID)
        switch survey.standing {
        case .alone:
            return aloneMargin(wasShared: early.wasShared, everyFileRead: early.unread.isEmpty)
        case .behind, .split, .rewound:
            return nil
        case .shared:
            // With Sync off the renewed login goes to no one, so every copy
            // renews as without Login Sync. A consent that does not read is
            // not taken for off: on, the source here renews for this Mac.
            guard early.consent != .off else { return CodexTokenRefresh.margin }
            guard early.consent == .on, early.settled, early.keyKept,
                  // A Mac with an app from before cannot open the renewed login:
                  // renewed early, it is left behind for days, and its Codex
                  // presents the spent token at its own five minutes.
                  survey.holders.values.allSatisfy({ $0 }),
                  // A Mac whose file is not read as it is now may hold this
                  // login, ahead, behind or as a source of its own: the Macs
                  // ranked here are not the ones it ranks, and it may not take
                  // what is renewed here.
                  early.unread.isEmpty,
                  survey.holdersWrittenAt.values.allSatisfy({ $0.timeIntervalSince(early.now) <= clockSkew }) else { return notEarly(rank: rank) }
            guard rank > 0 else {
                // The source stops half a turn before the first receiver's turn
                // opens, as each turn does before the next: a login renewed at
                // the last moment has that long to reach the receivers.
                guard let expiresIn, expiresIn > receiverMargin + receiverTurn / 2 else { return CodexTokenRefresh.margin }
                return sourceMargin
            }
            guard let turn = receiverTurn(rank: rank - 1), let expiresIn, expiresIn > turn.lowerBound else { return nil }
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
    /// not known: the source renews as without Login Sync, and the others do
    /// not renew, their Codex doing so at its own five minutes.
    static func notEarly(rank: Int) -> TimeInterval? {
        rank == 0 ? CodexTokenRefresh.margin : nil
    }

    /// How early a login is renewed when the last pass is not fresh enough to
    /// act on (`LoginSyncRound.fresh`) or this Mac has no mac id. The files as
    /// last read still say who holds it: a Mac not first among them, or whose
    /// rank is not known, does not renew, as in `notEarly`. Nor does a login
    /// once seen on another Mac (`LoginLineage.wasShared`) that no file read
    /// shows held now: that Mac may be its source, renewing at the same
    /// margin. Not renewed here, a copy is renewed by its own Codex at
    /// `CodexTokenRefresh.codexMargin`, as a receiver's is.
    static func unsureMargin(_ survey: Survey, macID: String?, wasShared: Bool) -> TimeInterval? {
        switch survey.standing {
        case .behind, .split, .rewound:
            return nil
        case .alone:
            return aloneMargin(wasShared: wasShared, everyFileRead: false)
        case .shared:
            guard let macID else { return nil }
            return notEarly(rank: rank(survey, macID: macID))
        }
    }

    /// How early a login no file read shows on another Mac is renewed: at the
    /// app's own margin, unless it was once seen on one (`LoginLineage.wasShared`)
    /// and a file not read as it is now may hide that Mac holding it still,
    /// maybe as its source renewing at the same margin. Only a login never
    /// seen elsewhere, or with every file read, is known to be this Mac's alone.
    static func aloneMargin(wasShared: Bool, everyFileRead: Bool) -> TimeInterval? {
        wasShared && !everyFileRead ? nil : CodexTokenRefresh.margin
    }

    /// How early a login is renewed when its line is not known: its lineage
    /// could not be read or recorded, its Login Identity (`identity` nil) could
    /// not be read, or it could not be told apart from a copy. Nothing then
    /// tells whether this Mac is behind, and a renewal here goes into no file
    /// (`LoginSyncKeeper` writes only logins with a line) and keeps no key, so
    /// no Mac holding the login could follow it. It is not renewed while a file
    /// read shows a login of its Login Identity on another Mac (its identity
    /// unknown: its token, or one renewed from it), nor once it was seen on one.
    static func blindMargin(identity: String?, head: String, among others: [LoginSyncRecord], wasShared: Bool) -> TimeInterval? {
        let held = others.contains { record in
            record.logins.contains { entry in
                guard let identity else { return entry.head == head || entry.lineage.contains(head) }
                return entry.identity == identity
            }
        }
        return held ? nil : aloneMargin(wasShared: wasShared, everyFileRead: false)
    }
}
