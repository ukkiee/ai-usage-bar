import Foundation

/// `rotation-lost.json` in the app's state folder: the Codex logins whose refresh
/// token was sent without its replacement being saved, or that the server refused
/// (`refusedStatus`, HTTP 401). Holds fingerprints only, never a token, keyed by
/// home, an entry to a line (`KeyedRecords`):
///
///     { "<home>": { "at": "...Z", "consumedRefreshSha256": "...", "newRefreshSha256": "..." } }
///     { "<home>": { "at": "...Z", "consumedRefreshSha256": "...", "refusedStatus": 401 } }
///
/// A token's entry is written before the token is sent, and taken back once the
/// answer is saved or none came. One left behind (the app ended in between, the
/// answer could not be saved, or the server refused the token) marks the stored token as spent: refreshing
/// again is pointless and the Account reads as an expired login until a new
/// login (`codex login`) changes the token, which clears the entry.
struct RotationLoss {
    let environment: Environment

    /// One read-modify-write at a time: Accounts are resolved concurrently.
    private static let lock = NSLock()

    var path: String { environment.stateDirectory + "/rotation-lost.json" }

    enum Standing: Equatable {
        /// No record for this home, or one for a login it no longer holds.
        case clear
        /// The stored token is the one sent without its answer saved: spent.
        case lost
        /// The record could not be read: the token may be spent, so it is not
        /// sent this round.
        case unknown
    }

    /// Whether `refreshToken` is one the app sent without saving what came back.
    func standing(home: String, refreshToken: String?) -> Standing {
        Self.lock.withLock {
            var entries: [String: [String: Any]]
            do {
                entries = try load()
            } catch {
                environment.log.log("codex \(home): could not read the lost rotation record (\(error)); not refreshing this round")
                return .unknown
            }
            guard let spent = entries[home]?["consumedRefreshSha256"] as? String else { return .clear }
            if let token = refreshToken, spent == LoginCopies.fingerprint(token) { return .lost }
            entries[home] = nil
            do {
                try store(entries)
                environment.log.log("codex \(home): the login changed since the lost rotation; clearing the record")
            } catch {
                environment.log.log("codex \(home): could not clear the lost rotation record (\(error))")
            }
            return .clear
        }
    }

    /// Records `refreshToken` as sent, before it is. False when that cannot be
    /// written, or when the record read here already holds it as spent (under
    /// any home: a copy's login is the same token); the token must then not be sent.
    func claim(home: String, sending refreshToken: String) -> Bool {
        Self.lock.withLock {
            do {
                var entries = try load()
                let fingerprint = LoginCopies.fingerprint(refreshToken)
                if let holder = entries.first(where: { $0.value["consumedRefreshSha256"] as? String == fingerprint })?.key {
                    environment.log.log("codex \(home): the refresh token is on record as spent (\(holder)); not sending it")
                    return false
                }
                entries[home] = entry(spent: refreshToken, received: nil)
                try store(entries)
                return true
            } catch {
                environment.log.log("codex \(home): could not record the token refresh before sending it (\(error)); not refreshing")
                return false
            }
        }
    }

    /// Takes back a claim whose token was not spent after all (no answer came) or
    /// whose answer was saved. One that cannot be taken back leaves the login
    /// reading as expired: the safe side.
    func release(home: String, sent refreshToken: String) {
        Self.lock.withLock {
            do {
                var entries = try load()
                guard entries[home]?["consumedRefreshSha256"] as? String == LoginCopies.fingerprint(refreshToken),
                      entries[home]?["newRefreshSha256"] == nil, entries[home]?["refusedStatus"] == nil else { return }
                entries[home] = nil
                try store(entries)
            } catch {
                environment.log.log("codex \(home): could not clear the token refresh record (\(error)); run `codex login` if the login reads expired")
            }
        }
    }

    /// The answer to a claimed token could not be saved, or the server refused
    /// it. The claim already marks the token spent, so a record that cannot be
    /// written here loses only the new token's fingerprint or the status.
    func record(home: String, spent: String, received: String?, refusedStatus: Int? = nil) {
        Self.lock.withLock {
            do {
                var entries = try load()
                var entry = entry(spent: spent, received: received)
                if let refusedStatus { entry["refusedStatus"] = refusedStatus }
                entries[home] = entry
                try store(entries)
            } catch {
                environment.log.log("codex \(home): could not record the lost rotation (\(error))")
            }
        }
    }

    private func entry(spent: String, received: String?) -> [String: Any] {
        var entry: [String: Any] = [
            "at": Self.atFormat.string(from: environment.clock.now()),
            "consumedRefreshSha256": LoginCopies.fingerprint(spent),
        ]
        if let received, !received.isEmpty { entry["newRefreshSha256"] = LoginCopies.fingerprint(received) }
        return entry
    }

    private func load() throws -> [String: [String: Any]] {
        try KeyedRecords.read(path, files: environment.files).compactMapValues { $0 as? [String: Any] }
    }

    private func store(_ entries: [String: [String: Any]]) throws {
        try KeyedRecords.write(entries, to: path, files: environment.files)
    }

    nonisolated(unsafe) private static let atFormat = ISO8601DateFormatter()
}
