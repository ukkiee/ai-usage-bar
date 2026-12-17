import Foundation

/// `codex-lineage.json` in the app's state folder: for each Codex home, the
/// refresh-token fingerprint it holds now (its head) and those it held before,
/// oldest first. Fingerprints only, never a token, an entry to a line
/// (`KeyedRecords`):
///
///     { "<home>": { "identity": "<sha256>", "head": "<sha256>", "lineage": ["<sha256>", ...] } }
///
/// A Mac whose head is in another Mac's lineage is behind it (ADR 0006). A head
/// is added to the lineage whoever replaced it: Codex, the app's own refresh, or
/// a login taken from another Mac.
struct LoginLineage {
    let environment: Environment

    /// One read-modify-write at a time: Accounts are resolved concurrently.
    private static let lock = NSLock()

    var path: String { environment.stateDirectory + "/codex-lineage.json" }

    struct Line: Equatable, Sendable {
        var identity: String
        var head: String
        var lineage: [String]
        /// `head` is one this home held before and moved on from (a backup put
        /// back, an old `auth.json` copied in): its token is spent, and
        /// `lineage` holds only what came before it. Never sealed or renewed.
        var rewound = false
        /// `rewound` only: what this home held after `head` and before its
        /// last head. Each was renewed into the next, so its token is spent: a
        /// login another Mac renewed to one of these is never taken. The last
        /// head is not one: no renewal from it is known, and a Mac ahead at it
        /// may hold it still live.
        var movedPast: [String] = []
    }

    /// Records that `home` holds `head` now and returns its line. A head that
    /// changed goes to the end of the lineage, kept to its last
    /// `LoginSyncCoding.longestLineage`; a login of another identity starts a
    /// line of its own. A head already in the lineage is a rewound login: the
    /// record is left as it is, so the newer heads never read as behind this
    /// one. nil when the record cannot be read or written: what came before is
    /// unknown, so the login takes no part in Login Sync.
    func observe(home: String, identity: String, head: String) -> Line? {
        Self.lock.withLock {
            var entries: [String: Any]
            do {
                entries = try KeyedRecords.read(path, files: environment.files)
            } catch {
                environment.log.log("login sync: could not read the login lineage (\(error))")
                return nil
            }
            let stored = Self.line(entries[home])
            let line: Line
            if let stored, stored.head == head, stored.identity == identity {
                return stored
            } else if let stored, stored.identity == identity, let index = stored.lineage.firstIndex(of: head) {
                return Line(identity: identity, head: head, lineage: Array(stored.lineage[..<index]), rewound: true,
                            movedPast: Array(stored.lineage[(index + 1)...]))
            } else if let stored, stored.identity == identity {
                line = Line(identity: identity, head: head, lineage: Array((stored.lineage + [stored.head]).suffix(LoginSyncCoding.longestLineage)))
            } else {
                line = Line(identity: identity, head: head, lineage: [])
            }
            var written: [String: Any] = ["identity": line.identity, "head": line.head, "lineage": line.lineage]
            // Seen on another Mac stays with the login, not with one token of it.
            if stored?.identity == identity, (entries[home] as? [String: Any])?["shared"] as? Bool == true { written["shared"] = true }
            entries[home] = written
            do {
                try KeyedRecords.write(entries, to: path, files: environment.files)
            } catch {
                environment.log.log("login sync: could not record the login lineage (\(error))")
                return nil
            }
            return line
        }
    }

    /// Records that another Mac was seen holding `home`'s login, a copy of it
    /// or one of its lineage, so removing the Account never signs it out even
    /// once no file shows that Mac (ADR 0011).
    func noteShared(home: String) {
        Self.lock.withLock {
            guard var entries = try? KeyedRecords.read(path, files: environment.files),
                  var entry = entries[home] as? [String: Any], entry["shared"] as? Bool != true else { return }
            entry["shared"] = true
            entries[home] = entry
            do {
                try KeyedRecords.write(entries, to: path, files: environment.files)
            } catch {
                environment.log.log("login sync: could not record that another Mac holds \(home)'s login (\(error))")
            }
        }
    }

    /// Another Mac was seen holding `home`'s login (`noteShared`); true too
    /// when the record does not read, since signing out a login another Mac
    /// holds ends it there.
    func wasShared(home: String) -> Bool {
        Self.lock.withLock {
            guard environment.files.mayExist(atPath: path) else { return false }
            guard let entries = try? KeyedRecords.read(path, files: environment.files) else { return true }
            return (entries[home] as? [String: Any])?["shared"] as? Bool == true
        }
    }

    private static func line(_ value: Any?) -> Line? {
        guard let entry = value as? [String: Any],
              let identity = entry["identity"] as? String, let head = entry["head"] as? String,
              let lineage = entry["lineage"] as? [String],
              LoginSyncCoding.isFingerprint(head), lineage.allSatisfy(LoginSyncCoding.isFingerprint) else { return nil }
        return Line(identity: identity, head: head, lineage: lineage)
    }
}

/// Whether ending a Codex login here, by `codex logout` or by a `codex login`
/// that finds it in the folder, would end it on another Mac too: the server
/// revokes the login, not one copy of it (ADR 0006, ADR 0011).
public struct SharedLogin: Sendable {
    let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    /// Another Mac holds it now, or was once seen holding it (`LoginLineage.noteShared`),
    /// even when no file shows that Mac any more.
    public func endsElsewhere(_ account: AccountSnapshot) -> Bool {
        account.isSharedWithOtherMacs || (account.provider == .codex && LoginLineage(environment: environment).wasShared(home: account.home))
    }
}
