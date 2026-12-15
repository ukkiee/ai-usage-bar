import CryptoKit
import Foundation

/// Finds Accounts that hold the same login: a backup folder with a copy of a
/// live credential, for instance. Compared by fingerprint so no second copy of a
/// secret is kept around.
///
/// A login found held twice is remembered, so the folder still holding it stays
/// a copy after the real login rotates away: its refresh token is spent by then.
/// It stops being one when it holds another login ("다시 로그인"). Kept in
/// `login-copies.json` in the app's state folder (fingerprints only, an entry to
/// a line: `{ "<sha256>": { "at": "...Z" } }`), and nowhere else: the app
/// started again must know every one. One that could not be written is kept in
/// memory for the rest of the run and goes into the next save; an app started
/// again meanwhile does not know it (spec 11).
struct LoginCopies {
    let environment: Environment

    /// One read-modify-write at a time; also guards `unsaved`.
    private static let lock = NSLock()
    /// Fingerprints this run knows as copies but could not write down, by record
    /// path, so another state folder (another test machine) never sees them.
    nonisolated(unsafe) private static var unsaved: [String: Set<String>] = [:]

    var path: String { environment.stateDirectory + "/login-copies.json" }

    static func fingerprint(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Account ids by what `ids(in:onDisk:)` could tell.
    struct Found: Equatable {
        /// Their refresh token another Account holds, or held when the two
        /// were last seen together.
        var copies: Set<String>
        /// Not known to be no copy (`AccountSnapshot.isCopyUnconfirmed`).
        var unconfirmed: Set<String>
    }

    /// The ids of every Account whose refresh token another Account holds, or
    /// held when the two were last seen together, and of those that cannot be
    /// told apart from one.
    ///
    /// `onDisk` is what a look at the login files found besides `logins`. A
    /// fingerprint no login holds is forgotten, but not while any login could not
    /// be read: the folder still holding it may be that one.
    func ids(in logins: [String: AccountLogin], onDisk: LoginScan) -> Found {
        var holders: [String: [String]] = [:]
        for (id, login) in logins {
            guard let token = login.refreshToken, !token.isEmpty else { continue }
            holders[Self.fingerprint(token), default: []].append(id)
        }
        let shared = Set(holders.filter { $0.value.count > 1 }.keys)
        return Self.lock.withLock {
            let remembered = Self.unsaved[path] ?? []
            let stored: [String: Any]
            do {
                stored = try KeyedRecords.read(path, files: environment.files)
            } catch {
                // What it holds is unknown: it is left as it is, and no refresh
                // token is sent meanwhile (`allowsRefreshing`).
                environment.log.log("accounts: could not read the login copies (\(error))")
                let known = remembered.union(shared)
                Self.unsaved[path] = known
                return Found(copies: Set(holders.filter { known.contains($0.key) }.values.joined()), unconfirmed: Set(logins.keys))
            }
            var known = Set(stored.keys).union(remembered).union(shared)
            let unread = logins.values.contains(.claude(.blocked)) || !onDisk.unreadable.isEmpty
            if !unread { known.formIntersection(Set(holders.keys).union(onDisk.fingerprints)) }
            if known == Set(stored.keys) || save(known, keeping: stored) {
                Self.unsaved[path] = nil
            } else {
                Self.unsaved[path] = known.subtracting(stored.keys)
            }
            return Found(copies: Set(holders.filter { known.contains($0.key) }.values.joined()),
                         unconfirmed: Self.unconfirmed(in: logins, onDisk: onDisk))
        }
    }

    /// Accounts whose login could not be compared with every other of its
    /// Provider: its own refresh token is unknown, or another login of that
    /// Provider could not be read and may hold the same one. The home or the
    /// settings that could not be read leave every Provider unknown.
    private static func unconfirmed(in logins: [String: AccountLogin], onDisk: LoginScan) -> Set<String> {
        let unreadClaude = logins.values.contains(.claude(.blocked)) || onDisk.unreadable.contains { !$0.hasSuffix("/auth.json") }
        let unreadCodex = onDisk.unreadable.contains { !$0.hasSuffix("/.credentials.json") }
        return Set(logins.filter { _, login in
            if (login.refreshToken ?? "").isEmpty { return true }
            switch login {
            case .claude: return unreadClaude
            case .codex: return unreadCodex
            }
        }.keys)
    }

    /// Whether the record of copies reads now; while it does not, what it
    /// holds is unknown.
    var recordReads: Bool {
        Self.lock.withLock { (try? KeyedRecords.read(path, files: environment.files)) != nil }
    }

    /// Whether `refreshToken` may be refreshed: not a remembered copy's, and the
    /// record of copies readable.
    func allowsRefreshing(_ refreshToken: String?) -> Bool {
        Self.lock.withLock {
            do {
                let stored = try KeyedRecords.read(path, files: environment.files)
                guard let refreshToken, !refreshToken.isEmpty else { return true }
                let fingerprint = Self.fingerprint(refreshToken)
                return stored[fingerprint] == nil && !(Self.unsaved[path]?.contains(fingerprint) ?? false)
            } catch {
                environment.log.log("accounts: could not read the login copies (\(error)); not refreshing")
                return false
            }
        }
    }

    private func save(_ fingerprints: Set<String>, keeping stored: [String: Any]) -> Bool {
        let at = Self.atFormat.string(from: environment.clock.now())
        let entries = Dictionary(uniqueKeysWithValues: fingerprints.map { ($0, stored[$0] ?? ["at": at]) })
        do {
            try KeyedRecords.write(entries, to: path, files: environment.files)
            return true
        } catch {
            environment.log.log("accounts: could not remember the login copies (\(error)); kept in memory until the app quits")
            return false
        }
    }

    nonisolated(unsafe) private static let atFormat = ISO8601DateFormatter()
}
