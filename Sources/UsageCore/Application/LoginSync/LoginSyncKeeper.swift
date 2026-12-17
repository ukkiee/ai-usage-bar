import Foundation

/// What Login Sync knows from its passes. nil in the snapshot while Mac Totals
/// is off: Login Sync writes and reads fingerprints whenever Mac Totals is on,
/// and seals logins only with "Share Codex login" on and a key.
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

    /// The key this Mac seals and takes logins with.
    public enum Key: Equatable, Sendable {
        /// "Share Codex login" is off: no key is used, whatever the key file holds.
        case off
        /// On, but this Mac has no Login Sync key yet.
        case missing
        /// On, and the key file is there but does not read.
        case unreadable
        case ready
    }

    public var status: Status
    public var key: Key
    /// When the last pass that read the other Macs' files ended.
    public var readAt: Date?
    /// Other Macs that seal with another key, by name: their logins do not open here.
    public var otherKeys: [String]
    /// This Mac's own file could not be written in the last pass.
    public var writeFailed: Bool
    /// The other Macs' files as last read in this run.
    var others: [LoginSyncRecord]

    public init(status: Status, key: Key = .ready, readAt: Date? = nil, otherKeys: [String] = [], writeFailed: Bool = false) {
        self.init(status: status, key: key, readAt: readAt, otherKeys: otherKeys, writeFailed: writeFailed, others: [])
    }

    init(status: Status, key: Key, readAt: Date? = nil, otherKeys: [String] = [], writeFailed: Bool = false, others: [LoginSyncRecord]) {
        self.status = status
        self.key = key
        self.readAt = readAt
        self.otherKeys = otherKeys
        self.writeFailed = writeFailed
        self.others = others
    }
}

/// What a pass writes: this Mac's Codex logins, read from their `auth.json` as
/// the pass runs, so a login Codex renewed since the round is what goes out.
struct LoginSyncInput: Sendable {
    struct Login: Sendable {
        var home: String
        var receives: Bool
    }

    var key: LoginSyncKeyUse
    var logins: [Login]
}

/// The key this Mac may seal and take logins with, from the setting and the key file.
enum LoginSyncKeyUse: Equatable, Sendable {
    case off
    case missing
    case unreadable
    case key(LoginSyncKey)

    /// "Share Codex login" off: the key file is not even read, so a key left
    /// there from before is never used.
    init(sharing: Bool, environment: Environment) {
        guard sharing else {
            self = .off
            return
        }
        switch LoginSyncKeyStore(environment: environment).load() {
        case .missing: self = .missing
        case .unreadable: self = .unreadable
        case .key(let key): self = .key(key)
        }
    }

    var key: LoginSyncKey? {
        guard case .key(let key) = self else { return nil }
        return key
    }

    var state: LoginSyncState.Key {
        switch self {
        case .off: .off
        case .missing: .missing
        case .unreadable: .unreadable
        case .key: .ready
        }
    }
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

    static func folder(_ drive: any CloudDrive) -> String { MacTotalsKeeper.folder(drive) + "/" + folderName }

    func pass(_ input: LoginSyncInput, environment: Environment) async -> LoginSyncState {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: self.runPass(input, environment: environment)) }
        }
    }

    /// Deletes this Mac's own file once Mac Totals is off, so nothing of it
    /// stays in iCloud Drive, and forgets what was read.
    func turnOff(environment: Environment) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.lastWritten = nil
                self.others = [:]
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
        let key = input.key.state
        guard let mac = MacTotalsMac.this(environment) else { return LoginSyncState(status: .noMacID, key: key) }
        let now = environment.clock.now()
        // What was read before stays known through a pass that fails: a login
        // known to be behind must not be renewed for want of a fresh read.
        var kept: [LoginSyncRecord] { Array(others.values) }
        do throws(CloudDriveError) {
            guard let root = try drive.item(atPath: drive.root), root.isFolder else { return LoginSyncState(status: .iCloudDriveOff, key: key, others: kept) }
            try drive.createFolder(atPath: MacTotalsKeeper.folder(drive))
            let folder = Self.folder(drive)
            try drive.createFolder(atPath: folder)
            try readOthers(in: folder, except: mac.id, now: now, environment: environment)
            let records = Array(others.values)
            let writeFailed = try write(record(input, mac: mac, now: now, others: records, environment: environment), folder: folder, now: now, environment: environment)
            let otherKeys = input.key.key.map { mine in records.filter { $0.keyCheck != mine.check }.map(\.macName).sorted() } ?? []
            return LoginSyncState(status: .ready, key: key, readAt: environment.clock.now(), otherKeys: otherKeys, writeFailed: writeFailed, others: records)
        } catch .denied {
            return LoginSyncState(status: .accessDenied, key: key, others: kept)
        } catch .absent {
            return LoginSyncState(status: .iCloudDriveOff, key: key, others: kept)
        } catch {
            environment.log.log("login sync: iCloud Drive failed: \(error)")
            return LoginSyncState(status: .failed(String(describing: error)), key: key, others: kept)
        }
    }

    /// This Mac's file as it should be now. A login goes in sealed only with a
    /// key, while another Mac is behind on it, and only when `auth.json` still
    /// holds the head the lineage names.
    private func record(_ input: LoginSyncInput, mac: MacTotalsMac, now: Date, others: [LoginSyncRecord], environment: Environment) -> LoginSyncRecord {
        let lineage = LoginLineage(environment: environment)
        let logins = input.logins.compactMap { login -> LoginSyncEntry? in
            guard let tokens = CodexAuthFile.tokens(home: login.home, files: environment.files),
                  let sealed = SealedLogin(tokens: tokens),
                  let identity = LoginIdentity.codex(idToken: sealed.idToken),
                  let line = lineage.observe(home: login.home, identity: identity, head: LoginCopies.fingerprint(sealed.refreshToken)) else { return nil }
            var entry = LoginSyncEntry(identity: identity, receives: login.receives, head: line.head, lineage: line.lineage,
                                       accessExpiresAt: CodexTokenRefresh.expiry(of: sealed.accessToken))
            guard let key = input.key.key,
                  case .shared(_, let behind) = LoginSyncPlan.standing(of: line, among: others).standing, behind > 0 else { return entry }
            do {
                entry.sealed = try LoginSeal.seal(sealed, key: key, macID: mac.id, identity: entry.identity, head: entry.head)
            } catch {
                environment.log.log("login sync: could not seal \(login.home): \(error)")
            }
            return entry
        }
        return LoginSyncRecord(macID: mac.id, macName: mac.name, writtenAt: now, keyCheck: input.key.key?.check, logins: logins)
    }

    /// Whether the write failed; a denial is thrown, since nothing else will work either.
    private func write(_ mine: LoginSyncRecord, folder: String, now: Date, environment: Environment) throws(CloudDriveError) -> Bool {
        if let last = lastWritten, last.logins == mine.logins, last.keyCheck == mine.keyCheck, last.macName == mine.macName,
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
    /// good read in this run; one gone from the folder is dropped.
    private func readOthers(in folder: String, except own: String, now: Date, environment: Environment) throws(CloudDriveError) {
        let drive = environment.cloudDrive
        var seen: [String: LoginSyncRecord] = [:]
        for name in try drive.fileNames(inFolder: folder) where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            // An iCloud conflict copy ("<id> 2.json") is not a Mac's file.
            guard MacLedgerCoding.isMacID(id), id != own else { continue }
            let path = folder + "/" + name
            guard let item = try drive.item(atPath: path), !item.isFolder else { continue }
            if item.isDataless {
                requestDownload(path, environment: environment)
                if let kept = others[id] { seen[id] = kept }
                continue
            }
            do {
                switch LoginSyncCoding.decode(try drive.contents(atPath: path, maxBytes: Self.largestFile)) {
                case .record(let record):
                    guard record.macID == id, now.timeIntervalSince(record.writtenAt) <= Self.forgottenAfter else { continue }
                    seen[id] = record
                case .newerFormat:
                    environment.log.log("login sync: \(name) is from a newer version of the app")
                    if let kept = others[id] { seen[id] = kept }
                case .unreadable(let reason):
                    environment.log.log("login sync: \(name) does not read (\(reason))")
                    if let kept = others[id] { seen[id] = kept }
                }
            } catch .notDownloaded {
                requestDownload(path, environment: environment)
                if let kept = others[id] { seen[id] = kept }
            } catch .denied {
                throw .denied
            } catch .absent {
                continue
            } catch {
                environment.log.log("login sync: could not read \(name): \(error)")
                if let kept = others[id] { seen[id] = kept }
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
