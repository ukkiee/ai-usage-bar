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
    /// The consent to Sync, the latest this Mac has seen (`LoginSyncConsentMark`).
    public var consent: LoginSyncConsentMark?
    /// The other Macs holding a Codex login this Mac holds, as the last pass
    /// that read the files found them, by name.
    public var peers: [LoginSyncPeer]
    /// Other Macs where "Sync" was pressed and is on, by name.
    public var pressedOn: [String]
    /// Macs behind on a login of this Mac's that it cannot seal it for: it
    /// holds no key of the token they hold. Their Codex presents a spent token;
    /// only signing in again there mends it.
    public var cannotReach: [String]
    /// This Mac's own file could not be written in the last pass.
    public var writeFailed: Bool
    /// The other Macs' files as last read in this run.
    var others: [LoginSyncRecord]
    /// Other Macs whose file is in the folder but the last pass could not read
    /// as it is now (not downloaded, from a newer app, does not read), read
    /// earlier in this run or never: their last good read, if any, stands in
    /// for it. A file not changed for `LoginSyncKeeper.forgottenAfter` is not counted.
    var unread: Set<String>

    public init(status: Status, readAt: Date? = nil, consent: LoginSyncConsentMark? = nil, peers: [LoginSyncPeer] = [], pressedOn: [String] = [],
                cannotReach: [String] = [], writeFailed: Bool = false) {
        self.init(status: status, readAt: readAt, consent: consent, peers: peers, pressedOn: pressedOn, cannotReach: cannotReach, writeFailed: writeFailed, others: [])
    }

    init(status: Status, readAt: Date? = nil, consent: LoginSyncConsentMark? = nil, peers: [LoginSyncPeer] = [], pressedOn: [String] = [],
         cannotReach: [String] = [], writeFailed: Bool = false, others: [LoginSyncRecord], unread: Set<String> = []) {
        self.status = status
        self.readAt = readAt
        self.consent = consent
        self.peers = peers
        self.pressedOn = pressedOn
        self.cannotReach = cannotReach
        self.writeFailed = writeFailed
        self.others = others
        self.unread = unread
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
    /// "Sync" was pressed on this Mac (`AppSettings.loginSyncOnHere`).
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
            let records = Array(others.values)
            let consent = mergeConsent(pressed: input.pressed, others: records, environment: environment)
            let made = record(input, consent: consent, mac: mac, now: now, others: records, environment: environment)
            let writeFailed = try write(made.record, folder: folder, now: now, environment: environment)
            let byName: ([LoginSyncRecord]) -> [LoginSyncRecord] = { $0.sorted { ($0.macName, $0.macID) < ($1.macName, $1.macID) } }
            let peers = byName(records.filter { made.peers.contains($0.macID) }).map { LoginSyncPeer(name: $0.macName, knowsChain: $0.knowsChain) }
            let pressedOn = consent?.on == true ? byName(records.filter(\.pressed)).map(\.macName) : []
            let cannotReach = byName(records.filter { made.cannotReach.contains($0.macID) }).map(\.macName)
            return LoginSyncState(status: .ready, readAt: environment.clock.now(), consent: consent, peers: peers, pressedOn: pressedOn, cannotReach: cannotReach,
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

    /// The latest consent of this Mac's and the other Macs' files, kept here
    /// when it is newer than what this Mac had. A Mac where a key was put in
    /// before ADR 0011 consented then, earlier than any consent with a time.
    private func mergeConsent(pressed: Bool, others: [LoginSyncRecord], environment: Environment) -> LoginSyncConsentMark? {
        let store = LoginSyncConsent(environment: environment)
        var local: LoginSyncConsentMark?
        switch store.load() {
        case .mark(let mark): local = mark
        case .none: local = pressed ? LoginSyncConsentMark(on: true, at: Date(timeIntervalSince1970: 0)) : nil
        case .unreadable: local = nil
        }
        let latest = LoginSyncConsentMark.latest([local] + others.map(\.consent))
        if let latest, latest != local {
            do {
                try store.save(latest)
            } catch {
                environment.log.log("login sync: could not keep the consent (\(error))")
            }
        }
        return latest
    }

    /// This Mac's file as it should be now, with the ids of the other Macs
    /// holding one of its logins and of those it cannot seal one for. The key
    /// of each login's token is kept whatever the consent, and the Macs behind
    /// are kept while it is on. A login goes in sealed for each, with the key
    /// of the token that Mac holds, until a file of it holds this head or one
    /// after it: after the consent is taken back too, for the Macs that were
    /// behind by then.
    private func record(_ input: LoginSyncInput, consent: LoginSyncConsentMark?, mac: MacTotalsMac, now: Date, others: [LoginSyncRecord],
                        environment: Environment) -> (record: LoginSyncRecord, peers: Set<String>, cannotReach: Set<String>) {
        let lineage = LoginLineage(environment: environment)
        let ring = LoginKeyRing(environment: environment)
        let fresh = freshIDs
        var peers: Set<String> = []
        var cannotReach: Set<String> = []
        var logins: [LoginSyncEntry] = []
        for home in input.homes {
            guard let tokens = CodexAuthFile.tokens(home: home, files: environment.files),
                  let sealed = SealedLogin(tokens: tokens),
                  let identity = LoginIdentity.codex(idToken: sealed.idToken),
                  let line = lineage.observe(home: home, identity: identity, head: LoginCopies.fingerprint(sealed.refreshToken)) else { continue }
            let survey = LoginSyncPlan.survey(of: line, among: others)
            peers.formUnion(survey.peers)
            if !survey.peers.isEmpty { lineage.noteShared(home: home) }
            var entry = LoginSyncEntry(identity: identity, receives: LoginSyncPlan.rank(survey, macID: mac.id) > 0, head: line.head, lineage: line.lineage,
                                       accessExpiresAt: CodexTokenRefresh.expiry(of: sealed.accessToken))
            let waiting: [String: LoginKeyRing.Waiting]
            do {
                try ring.keep(home: home, identity: identity, head: line.head, key: LoginTokenKey(refreshToken: sealed.refreshToken, identity: identity),
                              keep: line.rewound ? nil : line.lineage)
                waiting = try ring.update { entries in
                    var kept = entries[home] ?? LoginKeyRing.Entry(identity: identity)
                    kept.waiting = Self.waiting(kept.waiting, line: line, others: others, fresh: fresh, consented: consent?.on == true, now: now)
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
                for from in Set(waiting.values.map(\.head)).sorted() {
                    let macs = waiting.filter { $0.value.head == from }.map(\.key)
                    guard line.lineage.contains(from), let key = ring.key(home: home, identity: identity, head: from) else {
                        cannotReach.formUnion(macs)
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
        let record = LoginSyncRecord(macID: mac.id, macName: mac.name, writtenAt: now, loginChain: LoginSyncRecord.chain, consent: consent,
                                     pressed: input.pressed && consent?.on == true, logins: logins)
        return (record, peers, cannotReach)
    }

    private static func handsOn(_ standing: LoginSyncStanding) -> Bool {
        switch standing {
        case .alone, .shared: true
        case .behind, .split, .rewound: false
        }
    }

    /// The Macs behind on `line`. Only a file read as it is now moves one on
    /// or lets it go, and only by holding this head or one after it; a file
    /// gone, not downloaded or not readable keeps it. While Sync is on a Mac
    /// found behind is added. A Mac whose last file is older than
    /// `forgottenAfter` is gone; a file dated ahead of this Mac's clock is
    /// counted from when it was first seen, so it is forgotten as well.
    static func waiting(_ waiting: [String: LoginKeyRing.Waiting], line: LoginLineage.Line, others: [LoginSyncRecord], fresh: Set<String>,
                        consented: Bool, now: Date) -> [String: LoginKeyRing.Waiting] {
        var waiting = waiting
        for record in others where fresh.contains(record.macID) {
            guard let entry = record.logins.first(where: { $0.identity == line.identity }) else { continue }
            if entry.head == line.head || entry.lineage.contains(line.head) {
                waiting[record.macID] = nil
            } else if line.lineage.contains(entry.head), record.knowsChain, consented || waiting[record.macID] != nil {
                let writtenAt = record.writtenAt <= now ? record.writtenAt : min(waiting[record.macID]?.writtenAt ?? now, now)
                waiting[record.macID] = LoginKeyRing.Waiting(head: entry.head, writtenAt: writtenAt)
            }
        }
        return waiting.filter { now.timeIntervalSince($0.value.writtenAt) <= forgottenAfter }
    }

    /// Whether the write failed; a denial is thrown, since nothing else will work either.
    private func write(_ mine: LoginSyncRecord, folder: String, now: Date, environment: Environment) throws(CloudDriveError) -> Bool {
        if let last = lastWritten, last.logins == mine.logins, last.consent == mine.consent, last.pressed == mine.pressed, last.macName == mine.macName,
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
                switch LoginSyncCoding.decode(try drive.contents(atPath: path, maxBytes: Self.largestFile)) {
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
