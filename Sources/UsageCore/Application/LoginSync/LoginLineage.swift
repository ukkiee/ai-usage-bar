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
    }

    /// Records that `home` holds `head` now and returns its line. A head that
    /// changed goes to the end of the lineage, kept to its last
    /// `LoginSyncCoding.longestLineage`; a login of another identity starts a
    /// line of its own. nil when the record cannot be read or written: what
    /// came before is unknown, so the login takes no part in Login Sync.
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
            } else if let stored, stored.identity == identity {
                line = Line(identity: identity, head: head, lineage: Array((stored.lineage.filter { $0 != head } + [stored.head]).suffix(LoginSyncCoding.longestLineage)))
            } else {
                line = Line(identity: identity, head: head, lineage: [])
            }
            entries[home] = ["identity": line.identity, "head": line.head, "lineage": line.lineage]
            do {
                try KeyedRecords.write(entries, to: path, files: environment.files)
            } catch {
                environment.log.log("login sync: could not record the login lineage (\(error))")
                return nil
            }
            return line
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
