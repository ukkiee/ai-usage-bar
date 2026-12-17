import Foundation

/// `codex-login-keys.json` in the app's state folder, owner-only like the
/// `auth.json` it is drawn from (ADR 0011). For each Codex home: the key of
/// every refresh token of its lineage, never a token, and the Macs this Mac
/// seals the login for. A key is kept from the first round its token is seen,
/// so once Codex or the app renewed the login, the key of the old token is
/// still here to seal the new login for a Mac that holds the old one.
struct LoginKeyRing {
    let environment: Environment

    /// One read-modify-write at a time: Accounts are resolved concurrently,
    /// and the Login Sync pass runs on a queue of its own. The consent
    /// (`LoginSyncConsent`) is read and written under it too. Never taken
    /// while it is held: it is not recursive.
    static let lock = NSLock()

    var path: String { environment.stateDirectory + "/codex-login-keys.json" }

    struct Entry: Codable, Equatable, Sendable {
        var identity: String
        /// The key of each fingerprint, base64.
        var keys: [String: String] = [:]
        /// The Macs behind on this login that it is sealed for, by mac id: one
        /// for each fingerprint of this lineage a login in that Mac's file holds,
        /// since a Mac can hold this login in more than one Codex home.
        var waiting: [String: [Waiting]] = [:]
        /// Files dated ahead of this Mac's clock of Macs behind on this login,
        /// by mac id. Kept apart from `waiting`, so the same file read again
        /// once its Mac was let go from there does not start its month over.
        var ahead: [String: Ahead] = [:]
    }

    /// A file of another Mac dated ahead of this Mac's clock: its date, which
    /// tells the same file from a newer one, and when this Mac first read it.
    struct Ahead: Codable, Equatable, Sendable {
        var writtenAt: Date
        var seenAt: Date
    }

    /// A login of a Mac behind, as its file last read: the fingerprint it holds
    /// and when that Mac wrote the file. It stays until a file of that Mac that
    /// reads shows the login moved on (`LoginSyncKeeper.waiting`), or until
    /// the Mac is gone (`LoginSyncKeeper.forgottenAfter`).
    struct Waiting: Codable, Equatable, Sendable {
        var head: String
        var writtenAt: Date
    }

    /// The whole ring; `.unreadable` keeps nothing it cannot read from being
    /// written over by a save that starts from nothing.
    enum Loaded: Equatable {
        case entries([String: Entry])
        case unreadable
    }

    func load() -> Loaded {
        guard environment.files.mayExist(atPath: path) else { return .entries([:]) }
        guard let data = try? environment.files.contents(atPath: path),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return .unreadable }
        return .entries(entries)
    }

    /// Changes the ring under its lock. A ring that does not read is started
    /// over: the keys it held are lost, so no login is sealed for the heads
    /// they were of. Throws when it cannot be written.
    @discardableResult
    func update<T>(_ change: (inout [String: Entry]) -> T) throws -> T {
        try Self.lock.withLock {
            var entries: [String: Entry]
            switch load() {
            case .entries(let read): entries = read
            case .unreadable:
                environment.log.log("login sync: the login keys do not read; starting them over")
                entries = [:]
            }
            let before = entries
            let result = change(&entries)
            guard entries != before else { return result }
            if entries.isEmpty {
                try environment.files.removeFile(atPath: path)
            } else {
                try environment.files.createDirectory(atPath: environment.stateDirectory)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                try environment.files.writeOwnerOnly(try encoder.encode(entries), toPath: path)
            }
            return result
        }
    }

    /// Keeps the key of `head` for `home`, and of no fingerprint outside
    /// `keep` (its lineage) and the token `auth.json` holds now; a login of
    /// another identity starts over. Nothing is dropped while the app renews
    /// `home`: the renewal keeps the key of its new token before `auth.json`
    /// holds it (`CodexTokenRefresh.beforeSave`), and `keep` may have been
    /// read before that.
    func keep(home: String, identity: String, head: String, key: LoginTokenKey, keep: [String]? = nil) throws {
        try update { entries in
            var entry = entries[home].flatMap { $0.identity == identity ? $0 : nil } ?? Entry(identity: identity)
            entry.keys[head] = key.bytes.base64EncodedString()
            // Checked under this ring's lock, which the renewal's own keep
            // takes too: either the renewal has not kept its key yet, or it is
            // still running, or auth.json holds its token by now.
            if let keep, !RenewalGate.shared.isRenewing(home) {
                var kept = Set(keep + [head])
                if let onDisk = CodexAuth.read(home: home, files: environment.files)?.refreshToken, !onDisk.isEmpty {
                    kept.insert(LoginCopies.fingerprint(onDisk))
                }
                entry.keys = entry.keys.filter { kept.contains($0.key) }
            }
            entries[home] = entry
        }
    }

    /// The key of each fingerprint kept for `home`'s login, by fingerprint.
    func keys(home: String, identity: String) -> [String: LoginTokenKey] {
        guard case .entries(let entries) = Self.lock.withLock({ load() }), let entry = entries[home], entry.identity == identity else { return [:] }
        return entry.keys.compactMapValues { Data(base64Encoded: $0).flatMap(LoginTokenKey.init(bytes:)) }
    }

    func key(home: String, identity: String, head: String) -> LoginTokenKey? {
        guard case .entries(let entries) = Self.lock.withLock({ load() }), let entry = entries[home], entry.identity == identity,
              let text = entry.keys[head], let data = Data(base64Encoded: text) else { return nil }
        return LoginTokenKey(bytes: data)
    }

    func remove() throws {
        try Self.lock.withLock { try environment.files.removeFile(atPath: path) }
    }
}

extension LoginKeyRing.Entry {
    /// A ring without `ahead`, or with one Mac behind per mac id, reads as
    /// such rather than as unreadable, which would start it over and lose its keys.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        identity = try container.decode(String.self, forKey: .identity)
        keys = try container.decode([String: String].self, forKey: .keys)
        if let each = try? container.decode([String: [LoginKeyRing.Waiting]].self, forKey: .waiting) {
            waiting = each
        } else {
            waiting = try container.decode([String: LoginKeyRing.Waiting].self, forKey: .waiting).mapValues { [$0] }
        }
        ahead = try container.decodeIfPresent([String: LoginKeyRing.Ahead].self, forKey: .ahead) ?? [:]
    }
}

/// `codex-login-sync-consent.json` in the app's state folder: the latest
/// consent to Sync this Mac has seen (`LoginSyncConsentMark`), given here or
/// read in another Mac's file, so it holds after the Mac it was given on is gone.
public struct LoginSyncConsent: Sendable {
    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    var path: String { environment.stateDirectory + "/codex-login-sync-consent.json" }

    public enum Loaded: Equatable, Sendable {
        case none
        case mark(LoginSyncConsentMark)
        /// There, but does not read: taken as off, never as on.
        case unreadable
    }

    public func load() -> Loaded {
        guard environment.files.mayExist(atPath: path) else { return .none }
        guard let data = try? environment.files.contents(atPath: path),
              let mark = try? Self.decoder.decode(LoginSyncConsentMark.self, from: data) else { return .unreadable }
        return .mark(mark)
    }

    private func save(_ mark: LoginSyncConsentMark) throws {
        try environment.files.createDirectory(atPath: environment.stateDirectory)
        try environment.files.writeAtomically(try Self.encoder.encode(mark), toPath: path)
    }

    /// The latest of the consent kept here and `seen` in other Macs' files,
    /// kept here when it is newer. `seen` holds only marks this Mac checked
    /// (`LoginSyncRecord.checked`), so what is kept here was pressed here or
    /// checked here. Read, compared and written under the lock
    /// `press` takes, so a consent read before a press can never be written
    /// over it. With none kept, a Mac where "Sync" was pressed before ADR 0011
    /// consented then (`LoginSyncConsentMark.inherited`). A mark ahead of
    /// this Mac's clock (`LoginSyncConsentMark.isAhead`) is never taken, and
    /// one kept here is dropped as if none were kept, so it does not come back
    /// once the clock reaches it.
    func merge(_ seen: [LoginSyncConsentMark?], pressed: Bool) -> LoginSyncConsentMark? {
        let now = environment.clock.now()
        return LoginKeyRing.lock.withLock {
            let local: LoginSyncConsentMark?
            var dropped = false
            switch load() {
            case .mark(let mark) where !mark.isAhead(of: now): local = mark
            case .mark:
                dropped = true
                local = pressed ? .inherited : nil
            case .none: local = pressed ? .inherited : nil
            case .unreadable: local = nil
            }
            let latest = LoginSyncConsentMark.latest([local] + seen, now: now)
            do {
                if let latest, latest != local || dropped {
                    try save(latest)
                } else if latest == nil, dropped {
                    try environment.files.removeFile(atPath: path)
                }
            } catch {
                environment.log.log("login sync: could not keep the consent (\(error))")
            }
            return latest
        }
    }

    /// "Sync" (`on`) or "Stop Syncing" on this Mac: the consent, now or just
    /// after the one kept here (`LoginSyncConsentMark.press`), and
    /// `AppSettings.codexLoginSync`, which says where it was pressed. Returned:
    /// the consent stands, and the caller has the engine take it up
    /// (`UsageEngine.settingsChanged`). Thrown: nothing changed, the engine has
    /// nothing to take up. A consent file that is there but cannot be read is
    /// left as it is, since it could not be put back.
    ///
    /// The consent is what a pass applies, so both are written under the lock
    /// `merge` takes: no pass reads a consent that is then put back. When the
    /// setting cannot be saved the consent file is put back as it was; when
    /// that fails too the consent stands and is returned, with the setting as
    /// it was, so what the screen says is what the passes apply.
    public func press(_ on: Bool, settings: SettingsStore) throws -> AppSettings {
        let now = environment.clock.now()
        return try LoginKeyRing.lock.withLock {
            let before: Data? = environment.files.mayExist(atPath: path) ? try environment.files.contents(atPath: path) : nil
            let kept = before.flatMap { try? Self.decoder.decode(LoginSyncConsentMark.self, from: $0) }
            try save(LoginSyncConsentMark.press(on, now: now, after: kept))
            do {
                return try settings.update { $0.codexLoginSync = on }
            } catch {
                do {
                    if let before {
                        try environment.files.writeAtomically(before, toPath: path)
                    } else {
                        try environment.files.removeFile(atPath: path)
                    }
                } catch let undo {
                    environment.log.log("login sync: could not save the setting (\(error)) nor put the consent back (\(undo)); the consent stands")
                    return settings.load()
                }
                throw error
            }
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

/// `codex-login-sync.key`, the key an app before ADR 0011 had the user paste.
/// Nothing reads it any more; it is deleted once per run.
struct LegacyLoginSyncKey {
    let environment: Environment

    var path: String { environment.stateDirectory + "/codex-login-sync.key" }

    func remove() {
        guard environment.files.mayExist(atPath: path) else { return }
        do {
            try environment.files.removeFile(atPath: path)
        } catch {
            environment.log.log("login sync: could not delete the old key file: \(error)")
        }
    }
}
