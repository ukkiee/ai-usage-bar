import Foundation

/// `reset-claims.json` in the state folder: every claim about to be sent or
/// sent without a known result, one entry to a line keyed by its request id
/// (service, login owner's fingerprint, credit or grant id, request id, when it
/// was made). A claim whose answer was lost may have landed; sending it again
/// under the same request id lets the server answer "already done" instead of
/// spending a second credit, and the file keeps that id across a restart.
///
/// An id belongs to whoever owns the login (Claude's organization, Codex's
/// account), never to a home: two homes holding one login share it, and a home
/// logged into another organization must not use or drop the first one's id
/// (Claude grant ids are program names that other organizations share). Only a
/// sha256 fingerprint of the owner is written.
struct ResetClaims {
    let environment: Environment

    /// An id older than this is dropped.
    static let keptFor: TimeInterval = 30 * 86_400

    var path: String { environment.stateDirectory + "/reset-claims.json" }

    /// The first step of every press, before any request of it: reads the file,
    /// drops ids older than 30 days and writes it back. False when any of that
    /// fails, and then the press sends nothing: an id it might need could
    /// neither be found again nor kept.
    func prepare() -> Bool {
        let now = environment.clock.now()
        do {
            let entries = try KeyedRecords.read(path, files: environment.files)
            try save(entries.filter { !Self.isOld($0.value, now: now) })
            return true
        } catch {
            environment.log.log("reset claims: could not read and write \(path) (\(error)); nothing is sent")
            return false
        }
    }

    /// At launch: drops ids older than 30 days. A file with none to drop is
    /// left as it is.
    func dropOld() {
        let now = environment.clock.now()
        guard let entries = try? KeyedRecords.read(path, files: environment.files) else { return }
        let kept = entries.filter { !Self.isOld($0.value, now: now) }
        guard kept.count != entries.count else { return }
        do {
            try save(kept)
        } catch {
            environment.log.log("reset claims: could not drop old request ids (\(error))")
        }
    }

    /// The request id a "Use" claims `credit` with for the login `owner` owns:
    /// the one a claim with no known result left for it, or a new one, on disk
    /// before this returns. nil when the file cannot be read or written, and
    /// then no claim may go out: a later press could not find this id again.
    ///
    /// An entry that names no owner (only a home) is never taken: nothing
    /// tells which login it was sent for. It goes when it is 30 days old.
    func requestID(owner: String, service: Provider, credit: String) -> String? {
        let now = environment.clock.now()
        var entries: [String: Any]
        do {
            entries = try KeyedRecords.read(path, files: environment.files).filter { !Self.isOld($0.value, now: now) }
        } catch {
            environment.log.log("reset claims: could not read \(path) (\(error)); no claim is sent")
            return nil
        }
        let fingerprint = LoginCopies.fingerprint(owner)
        func entry(_ key: String) -> [String: Any]? {
            guard let entry = entries[key] as? [String: Any], entry["requestId"] as? String == key,
                  entry["service"] as? String == service.rawValue, entry["credit"] as? String == credit else { return nil }
            return entry
        }
        let id: String
        if let mine = entries.keys.sorted().first(where: { entry($0)?["owner"] as? String == fingerprint }) {
            id = mine
        } else {
            id = UUID().uuidString.lowercased()
            entries[id] = Self.entry(service: service, owner: fingerprint, credit: credit, id: id, made: Self.stamp(now))
        }
        do {
            try save(entries)
        } catch {
            environment.log.log("reset claims: could not write \(path) (\(error)); no claim is sent")
            return nil
        }
        return id
    }

    /// Whether `requestID` is still on disk for this owner's credit, as
    /// "Check Again" needs it to be: false once its claim has a known result,
    /// here or in another folder or run. nil when the file cannot be read.
    func holds(_ requestID: String, owner: String, service: Provider, credit: String) -> Bool? {
        let entries: [String: Any]
        do {
            entries = try KeyedRecords.read(path, files: environment.files)
        } catch {
            environment.log.log("reset claims: could not read \(path) (\(error)); no claim is sent")
            return nil
        }
        guard let entry = entries[requestID] as? [String: Any] else { return false }
        return entry["requestId"] as? String == requestID && entry["service"] as? String == service.rawValue
            && entry["credit"] as? String == credit && entry["owner"] as? String == LoginCopies.fingerprint(owner)
    }

    /// Drops `requestID` once its claim has a known result. When that fails the
    /// id stays: a later claim of the same credit sends it again and is told
    /// it was already done, which spends nothing.
    func settle(_ requestID: String) {
        do {
            var entries = try KeyedRecords.read(path, files: environment.files)
            guard entries.removeValue(forKey: requestID) != nil else { return }
            try save(entries)
        } catch {
            environment.log.log("reset claims: could not drop a settled request id (\(error))")
        }
    }

    private func save(_ entries: [String: Any]) throws {
        try KeyedRecords.write(entries, to: path, files: environment.files)
    }

    private static func entry(service: Provider, owner: String, credit: String, id: String, made: String) -> [String: Any] {
        ["service": service.rawValue, "owner": owner, "credit": credit, "requestId": id, "createdAt": made]
    }

    /// Only an entry whose making time can be read is ever old.
    private static func isOld(_ value: Any, now: Date) -> Bool {
        guard let text = (value as? [String: Any])?["createdAt"] as? String, let made = ClaudeUsage.isoDate(text) else { return false }
        return now.timeIntervalSince(made) > keptFor
    }

    private static func stamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
