import Foundation

/// What Login Sync knows from its passes. nil in the snapshot while Mac Totals
/// is off: Login Sync writes and reads fingerprints whenever Mac Totals is on,
/// and seals logins only while Sync is on for them (ADR 0011).
public struct LoginSyncState: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// No pass has ended yet.
        case checking
        case ready
        case iCloudDriveOff
        case accessDenied
        /// The hardware UUID could not be read, so this Mac has no file of its own.
        case noMacID
        case failed(String)
    }

    public var status: Status
    /// When the last pass that read the other Macs' files ended.
    public var readAt: Date?
    /// The consent to Sync of each Login Identity, the latest this Mac has
    /// seen (`LoginSyncConsentMark`), by Login Identity.
    public var consents: [String: LoginSyncConsentMark]
    /// The consent kept here did not read, so a Login Identity missing from
    /// `consents` may have been given one all the same.
    var consentUnread: Bool
    /// The other Macs holding any Codex login this Mac holds, as the last pass
    /// that read the files found them, by name.
    public var peers: [LoginSyncPeer]
    /// What the last pass found for each Codex login, by Account id (its home):
    /// an Account's screen speaks only of the Macs holding its own login.
    public var logins: [String: LoginSyncLogin]
    /// Other Macs where "Sync" was pressed and is on for a login on here, by name.
    public var pressedOn: [String]
    /// This Mac's own file could not be written in the last pass.
    public var writeFailed: Bool
    /// The other Macs' files as last read in this run, each consent left out
    /// unless this Mac checked its tag (`LoginSyncRecord.checked`).
    var others: [LoginSyncRecord]
    /// Other Macs whose file is in the folder but the last pass could not read
    /// as it is now (not downloaded, from a newer app, does not read), read
    /// earlier in this run or never: their last good read, if any, stands in
    /// for it. A file not changed for `LoginSyncKeeper.forgottenAfter` is not counted.
    var unread: Set<String>

    public init(status: Status, readAt: Date? = nil, consents: [String: LoginSyncConsentMark] = [:], peers: [LoginSyncPeer] = [],
                logins: [String: LoginSyncLogin] = [:], pressedOn: [String] = [], writeFailed: Bool = false) {
        self.init(status: status, readAt: readAt, consents: consents, peers: peers, logins: logins, pressedOn: pressedOn, writeFailed: writeFailed, others: [])
    }

    init(status: Status, readAt: Date? = nil, consents: [String: LoginSyncConsentMark] = [:], consentUnread: Bool = false, peers: [LoginSyncPeer] = [],
         logins: [String: LoginSyncLogin] = [:], pressedOn: [String] = [], writeFailed: Bool = false, others: [LoginSyncRecord], unread: Set<String> = []) {
        self.status = status
        self.readAt = readAt
        self.consents = consents
        self.consentUnread = consentUnread
        self.peers = peers
        self.logins = logins
        self.pressedOn = pressedOn
        self.writeFailed = writeFailed
        self.others = others
        self.unread = unread
    }
}

/// One Codex login of this Mac against the other Macs' files.
public struct LoginSyncLogin: Equatable, Sendable {
    /// The other Macs holding this login, by name.
    public var peers: [LoginSyncPeer]
    /// Macs behind on this login that this Mac cannot seal it for: it holds no
    /// key of the token they hold. Their Codex presents a spent token; only
    /// this login's newest auth.json copied there mends it.
    public var cannotReach: [String]

    public init(peers: [LoginSyncPeer] = [], cannotReach: [String] = []) {
        self.peers = peers
        self.cannotReach = cannotReach
    }
}

/// Another Mac holding a Codex login this Mac holds: the same login, or one
/// of its lineage, ahead of this Mac or behind it.
public struct LoginSyncPeer: Equatable, Sendable {
    public var name: String
    /// Its app knows token-keyed Login Sync (`LoginSyncRecord.loginChain`).
    /// One from before can neither take a login renewed here nor hand one over.
    public var knowsChain: Bool

    public init(name: String, knowsChain: Bool = true) {
        self.name = name
        self.knowsChain = knowsChain
    }
}

/// What a pass writes: this Mac's Codex logins, read from their `auth.json` as
/// the pass runs, so a login Codex renewed since the round is what goes out.
struct LoginSyncInput: Sendable {
    /// "Sync" was pressed on this Mac (`AppSettings.loginSyncOnHere`): the
    /// file says so for each login whose consent is on.
    var pressed: Bool
    var homes: [String]
}

/// Writes this Mac's Login Sync file and reads every other Mac's (ADR 0006).
/// One pass at a time, on a queue of its own, like `MacTotalsKeeper`: a file
/// call can wait on macOS's permission prompt or on iCloud. Its state is
/// touched only on that queue.
final class LoginSyncKeeper: @unchecked Sendable {
    static let folderName = "codex-logins"
    /// This Mac's file is written again this often when nothing in it changed,
    /// so the other Macs can tell it is running.
    static let heartbeat: TimeInterval = 30 * 60
    static let largestFile = 1024 * 1024
    /// A Mac whose file is older than this is taken as gone: no login is
    /// sealed for it, which would otherwise stay in iCloud Drive for good.
    static let forgottenAfter: TimeInterval = 30 * 24 * 60 * 60

    private let queue = DispatchQueue(label: "io.github.ukkiee.ai-usage-bar.login-sync")
    private var lastWritten: LoginSyncRecord?
    private var others: [String: LoginSyncRecord] = [:]
    /// Mac ids whose file the last pass read as it is now.
    private var freshIDs: Set<String> = []
    /// Mac ids whose file the last pass found but could not read as it is now.
    private var unreadIDs: Set<String> = []

    static func folder(_ drive: any CloudDrive) -> String { MacTotalsKeeper.folder(drive) + "/" + folderName }

    func pass(_ input: LoginSyncInput, environment: Environment) async -> LoginSyncState {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: self.runPass(input, environment: environment)) }
        }
    }

    /// Deletes this Mac's own file once Mac Totals is off, so nothing of it
    /// stays in iCloud Drive, and the keys kept for links, and forgets what was read.
    func turnOff(environment: Environment) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.lastWritten = nil
                self.others = [:]
                self.freshIDs = []
                self.unreadIDs = []
                do {
                    try LoginKeyRing(environment: environment).remove()
                } catch {
                    environment.log.log("login sync: could not delete the login keys: \(error)")
                }
                if let mac = MacTotalsMac.this(environment) {
                    let drive = environment.cloudDrive
                    do {
                        try drive.removeFile(atPath: Self.folder(drive) + "/" + mac.id + ".json")
                    } catch {
                        environment.log.log("login sync: could not delete this Mac's file: \(error)")
                    }
                }
                done.resume()
            }
        }
    }

    private func runPass(_ input: LoginSyncInput, environment: Environment) -> LoginSyncState {
        let drive = environment.cloudDrive
        guard let mac = MacTotalsMac.this(environment) else { return LoginSyncState(status: .noMacID) }
        let now = environment.clock.now()
        // What was read before stays known through a pass that fails: a login
        // known to be behind must not be renewed for want of a fresh read.
        var kept: [LoginSyncRecord] { Array(others.values) }
        var unread: Set<String> { Set(others.keys).union(unreadIDs) }
        do throws(CloudDriveError) {
            guard let root = try drive.item(atPath: drive.root), root.isFolder else { return LoginSyncState(status: .iCloudDriveOff, others: kept, unread: unread) }
            try drive.createFolder(atPath: MacTotalsKeeper.folder(drive))
            let folder = Self.folder(drive)
            try drive.createFolder(atPath: folder)
            try readOthers(in: folder, except: mac.id, now: now, environment: environment)
            let locals = locals(input.homes, environment: environment)
            // A consent another Mac's file carries stands only for a Login
            // Identity whose login held here now checks its tag; a rewound
            // head is spent, so a tag made with it proves nothing.
            let heads = locals.filter { !$0.line.rewound }.map {
                LoginSyncConsentTag.Head(identity: $0.identity, head: $0.line.head, key: LoginTokenKey(refreshToken: $0.sealed.refreshToken, identity: $0.identity))
            }
            let records = others.values.map { $0.checked(by: heads) }
            let (consents, consentUnread) = LoginSyncConsent(environment: environment)
                .merge(records.map(\.consents), held: Set(locals.map(\.identity)), pressed: input.pressed)
            let made = record(locals, pressed: input.pressed, consents: consents, mac: mac, now: now, others: records, environment: environment)
            let writeFailed = try write(made.record, folder: folder, now: now, environment: environment)
            let byName: ([LoginSyncRecord]) -> [LoginSyncRecord] = { $0.sorted { ($0.macName, $0.macID) < ($1.macName, $1.macID) } }
            let peers: (Set<String>) -> [LoginSyncPeer] = { ids in
                byName(records.filter { ids.contains($0.macID) }).map { LoginSyncPeer(name: $0.macName, knowsChain: $0.knowsChain) }
            }
            let logins = made.logins.mapValues { login in
                LoginSyncLogin(peers: peers(login.peers), cannotReach: byName(records.filter { login.cannotReach.contains($0.macID) }).map(\.macName))
            }
            let onHere = Set(locals.map(\.identity).filter { consents[$0]?.on == true })
            let pressedOn = byName(records.filter { !$0.pressed.isDisjoint(with: onHere) }).map(\.macName)
            return LoginSyncState(status: .ready, readAt: environment.clock.now(), consents: consents, consentUnread: consentUnread,
                                  peers: peers(made.logins.values.reduce(into: Set()) { $0.formUnion($1.peers) }), logins: logins, pressedOn: pressedOn,
                                  writeFailed: writeFailed, others: records, unread: unreadIDs)
        } catch .denied {
            return LoginSyncState(status: .accessDenied, others: kept, unread: unread)
        } catch .absent {
            return LoginSyncState(status: .iCloudDriveOff, others: kept, unread: unread)
        } catch {
            environment.log.log("login sync: iCloud Drive failed: \(error)")
            return LoginSyncState(status: .failed(String(describing: error)), others: kept, unread: unread)
        }
    }

    /// A Codex login of this Mac, read from its `auth.json` in this pass.
    private struct Local {
        var home: String
        var sealed: SealedLogin
        var identity: String
        var line: LoginLineage.Line
    }

    private func locals(_ homes: [String], environment: Environment) -> [Local] {
        let lineage = LoginLineage(environment: environment)
        return homes.compactMap { home in
            guard let tokens = CodexAuthFile.tokens(home: home, files: environment.files),
                  let sealed = SealedLogin(tokens: tokens),
                  let identity = LoginIdentity.codex(idToken: sealed.idToken),
                  let line = lineage.observe(home: home, identity: identity, head: LoginCopies.fingerprint(sealed.refreshToken)) else { return nil }
            return Local(home: home, sealed: sealed, identity: identity, line: line)
        }
    }

    /// This Mac's file as it should be now, with, by home, the ids of the other
    /// Macs holding that login and of those it cannot seal it for. The key
    /// of each login's token is kept whatever the consent, and the Macs behind
    /// are kept while the consent of its Login Identity is on. A login goes in sealed for each, with the key
    /// of the token that Mac holds, until a file of it holds this head or one
    /// after it: after the consent is taken back too, for the Macs that were
    /// behind by then. Each login carries the consent of its Login Identity
    /// tagged with the key of every fingerprint of its lineage kept here, so a
    /// Mac at any of them can check it. The file carries the consent only of
    /// the Login Identities of the logins in it.
    private func record(_ locals: [Local], pressed: Bool, consents: [String: LoginSyncConsentMark], mac: MacTotalsMac, now: Date, others: [LoginSyncRecord],
                        environment: Environment) -> (record: LoginSyncRecord, logins: [String: (peers: Set<String>, cannotReach: Set<String>)]) {
        let lineage = LoginLineage(environment: environment)
        let ring = LoginKeyRing(environment: environment)
        let fresh = freshIDs
        var found: [String: (peers: Set<String>, cannotReach: Set<String>)] = [:]
        var logins: [LoginSyncEntry] = []
        for local in locals {
            let (home, sealed, identity, line) = (local.home, local.sealed, local.identity, local.line)
            let survey = LoginSyncPlan.survey(of: line, among: others)
            found[home, default: ([], [])].peers.formUnion(survey.peers)
            if !survey.peers.isEmpty { lineage.noteShared(home: home) }
            var entry = LoginSyncEntry(identity: identity, receives: LoginSyncPlan.rank(survey, macID: mac.id) > 0, head: line.head, lineage: line.lineage,
                                       accessExpiresAt: CodexTokenRefresh.expiry(of: sealed.accessToken))
            let tagged = Set(line.lineage + [line.head])
            var keys = ring.keys(home: home, identity: identity).filter { tagged.contains($0.key) }
            keys[line.head] = LoginTokenKey(refreshToken: sealed.refreshToken, identity: identity)
            entry.consentTags = LoginSyncConsentTag.tags(consents[identity], identity: identity, keys: keys)
            let waiting: [String: [LoginKeyRing.Waiting]]
            do {
                try ring.keep(home: home, identity: identity, head: line.head, key: LoginTokenKey(refreshToken: sealed.refreshToken, identity: identity),
                              keep: line.rewound ? nil : line.lineage)
                waiting = try ring.update { entries in
                    var kept = entries[home] ?? LoginKeyRing.Entry(identity: identity)
                    kept = Self.waiting(kept, line: line, others: others, fresh: fresh, consented: consents[identity]?.on == true, now: now)
                    entries[home] = kept
                    return kept.waiting
                }
            } catch {
                environment.log.log("login sync: could not keep the login keys of \(home) (\(error))")
                logins.append(entry)
                continue
            }
            // Behind, split or rewound, the login here is spent: never handed on.
            // Alone, the Mac behind may only be out of sight for now.
            if Self.handsOn(survey.standing), !line.rewound {
                let behind = waiting.flatMap { id, logins in logins.map { (macID: id, head: $0.head) } }
                for from in Set(behind.map(\.head)).sorted() {
                    let macs = behind.filter { $0.head == from }.map(\.macID)
                    guard line.lineage.contains(from), let key = ring.key(home: home, identity: identity, head: from) else {
                        found[home, default: ([], [])].cannotReach.formUnion(macs)
                        continue
                    }
                    do {
                        entry.sealed.append(SealedFor(from: from, login: try LoginSeal.seal(sealed, key: key, macID: mac.id, identity: identity, to: line.head, from: from)))
                    } catch {
                        environment.log.log("login sync: could not seal \(home): \(error)")
                    }
                }
            }
            logins.append(entry)
        }
        let held = Set(locals.map(\.identity))
        let written = consents.filter { held.contains($0.key) }
        let record = LoginSyncRecord(macID: mac.id, macName: mac.name, writtenAt: now, loginChain: LoginSyncRecord.chain, consents: written,
                                     pressed: pressed ? Set(written.filter { $0.value.on }.keys) : [], logins: logins)
        return (record, found)
    }

    private static func handsOn(_ standing: LoginSyncStanding) -> Bool {
        switch standing {
        case .alone, .shared: true
        case .behind, .split, .rewound: false
        }
    }

    /// The Macs behind on `line`, each at every fingerprint of this lineage a
    /// login in its file holds (`LoginSyncPlan.relation`, as the survey reads
    /// them). Only a file read as it is now moves one on or lets it go: one
    /// holding a login of this lineage, behind, at this head, after it, or at
    /// one this rewound home moved past, lets go every fingerprint no login of
    /// it is behind at any more; a file gone, not downloaded or not readable,
    /// or holding no login of this lineage, keeps them. While Sync is on a Mac found behind is added.
    /// While it is off nothing is added or moved on: a fingerprint kept keeps
    /// the date it had when Sync was last seen on, so no file written since
    /// puts off its end, and one no login of that Mac holds any more is let
    /// go. A Mac whose last file is older than
    /// `forgottenAfter` is gone; a file dated ahead of this Mac's clock is
    /// counted from when this Mac first read that same file (`LoginKeyRing.Ahead`),
    /// so it is forgotten as well and stays forgotten while it does not change.
    static func waiting(_ kept: LoginKeyRing.Entry, line: LoginLineage.Line, others: [LoginSyncRecord], fresh: Set<String>,
                        consented: Bool, now: Date) -> LoginKeyRing.Entry {
        var kept = kept
        for record in others where fresh.contains(record.macID) {
            let id = record.macID
            var behind: Set<String> = []
            var movedOn = false
            for entry in record.logins {
                switch LoginSyncPlan.relation(of: entry, to: line) {
                case .same, .ahead, .movedPast: movedOn = true
                // An app from before token keys cannot open what is sealed for it.
                case .behind where record.knowsChain: behind.insert(entry.head)
                case .behind, .split, .unrelated, .otherIdentity: break
                }
            }
            guard !behind.isEmpty else {
                kept.ahead[id] = nil
                if movedOn { kept.waiting[id] = nil }
                continue
            }
            let since: Date
            if record.writtenAt <= now {
                kept.ahead[id] = nil
                since = record.writtenAt
            } else {
                let seen = kept.ahead[id].flatMap { $0.writtenAt == record.writtenAt ? $0 : nil } ?? LoginKeyRing.Ahead(writtenAt: record.writtenAt, seenAt: now)
                kept.ahead[id] = seen
                since = min(seen.seenAt, now)
            }
            let left = consented
                ? behind.sorted().map { LoginKeyRing.Waiting(head: $0, writtenAt: since) }
                : (kept.waiting[id] ?? []).filter { behind.contains($0.head) }
            kept.waiting[id] = left.isEmpty ? nil : left
        }
        kept.waiting = kept.waiting.compactMapValues { logins in
            let left = logins.filter { now.timeIntervalSince($0.writtenAt) <= forgottenAfter }
            return left.isEmpty ? nil : left
        }
        return kept
    }

    /// Whether the write failed; a denial is thrown, since nothing else will work either.
    private func write(_ mine: LoginSyncRecord, folder: String, now: Date, environment: Environment) throws(CloudDriveError) -> Bool {
        if let last = lastWritten, last.logins == mine.logins, last.consents == mine.consents, last.pressed == mine.pressed, last.macName == mine.macName,
           now >= last.writtenAt, now.timeIntervalSince(last.writtenAt) < Self.heartbeat {
            return false
        }
        do {
            let data = try LoginSyncCoding.encode(mine)
            try environment.cloudDrive.writeAtomically(data, toPath: folder + "/" + mine.macID + ".json")
            lastWritten = mine
            return false
        } catch CloudDriveError.denied {
            throw .denied
        } catch {
            environment.log.log("login sync: could not write this Mac's file: \(error)")
            return true
        }
    }

    /// Reads every other Mac's file. One that cannot be read now keeps its last
    /// good read in this run and is unread; one gone from the folder is dropped.
    private func readOthers(in folder: String, except own: String, now: Date, environment: Environment) throws(CloudDriveError) {
        let drive = environment.cloudDrive
        var seen: [String: LoginSyncRecord] = [:]
        var fresh: Set<String> = []
        var unread: Set<String> = []
        defer {
            freshIDs = fresh
            unreadIDs = unread
        }
        for name in try drive.fileNames(inFolder: folder) where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            // An iCloud conflict copy ("<id> 2.json") is not a Mac's file.
            guard MacLedgerCoding.isMacID(id), id != own else { continue }
            let path = folder + "/" + name
            guard let item = try drive.item(atPath: path), !item.isFolder else { continue }
            // Its content is not known, so its age is the file's: one left
            // broken or never downloaded stops counting once it is a month old.
            let notRead = {
                if let kept = self.others[id] { seen[id] = kept }
                if now.timeIntervalSince(item.modifiedAt) <= Self.forgottenAfter { unread.insert(id) }
            }
            if item.isDataless {
                requestDownload(path, environment: environment)
                notRead()
                continue
            }
            do {
                switch LoginSyncCoding.decode(try drive.contents(atPath: path, maxBytes: Self.largestFile), now: now) {
                case .record(let record):
                    guard now.timeIntervalSince(record.writtenAt) <= Self.forgottenAfter else { continue }
                    guard record.macID == id else {
                        environment.log.log("login sync: \(name) holds another Mac's id")
                        notRead()
                        continue
                    }
                    seen[id] = record
                    fresh.insert(id)
                case .newerFormat:
                    environment.log.log("login sync: \(name) is from a newer version of the app")
                    notRead()
                case .unreadable(let reason):
                    environment.log.log("login sync: \(name) does not read (\(reason))")
                    notRead()
                }
            } catch .notDownloaded {
                requestDownload(path, environment: environment)
                notRead()
            } catch .denied {
                throw .denied
            } catch .absent {
                continue
            } catch {
                environment.log.log("login sync: could not read \(name): \(error)")
                notRead()
            }
        }
        others = seen
    }

    private func requestDownload(_ path: String, environment: Environment) {
        do {
            try environment.cloudDrive.requestDownload(atPath: path)
        } catch {
            environment.log.log("login sync: could not ask iCloud to download \((path as NSString).lastPathComponent): \(error)")
        }
    }
}
