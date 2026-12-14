import Foundation

/// Refreshes a Codex Account's access token shortly before it expires and saves
/// the rotated login into its `auth.json`, the one credential file the app ever
/// writes (spec 4.3). The server rotates the refresh token on every refresh, so
/// once an answer arrives the copy on disk is spent: everything after the request
/// is about never losing the replacement.
struct CodexTokenRefresh {
    static let url = URL(string: "https://auth.openai.com/oauth/token")!
    static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    /// Refresh when the token has this long or less left.
    static let margin: TimeInterval = 5 * 60
    /// The token request's whole time limit, not only between packets.
    static let requestTimeout: TimeInterval = 15
    /// How long to wait for Codex to let go of each of its commit locks
    /// (`commitLocks`). Codex holds one only to re-read, compare and write,
    /// never across a request.
    static let defaultLockWait: TimeInterval = 2
    /// The latest a refresh lets its home go (`RenewalGate.leave`), counted
    /// from when it entered: the request, then the wait for each commit lock
    /// before the save. The save itself is one local file write.
    static let latestEnd = requestTimeout + Double(commitLockCount) * defaultLockWait

    let environment: Environment
    var lockWait: TimeInterval = Self.defaultLockWait

    /// The login the limit read should use. A copy is never refreshed:
    /// refreshing a copy rotates the real login out from under it. `mayAsk` is
    /// the engine's check that the Account is not hidden by now; it is asked
    /// last, after the record is written, so nothing is awaited between it and
    /// the request. A home being removed (`RenewalGate`) sends nothing; one
    /// sent holds the removal's sign-out until its answer is saved or given up.
    ///
    /// A login whose rotation was lost comes back with an empty access token,
    /// which the limit read takes as an expired login without sending anything.
    func resolve(_ account: AccountSnapshot, auth: CodexAuth, mayAsk: () async -> Bool) async -> CodexAuth {
        let lost = RotationLoss(environment: environment)
        switch lost.standing(home: account.home, refreshToken: auth.refreshToken) {
        case .lost:
            environment.log.log("codex \(account.home): the stored refresh token is on record as spent (rotation lost or refused); run `codex login` to recover")
            return Self.expired(auth)
        case .unknown:
            return auth
        case .clear:
            break
        }
        guard !account.isCopy,
              let refreshToken = auth.refreshToken, !refreshToken.isEmpty,
              let exp = Self.expiry(of: auth.accessToken),
              exp.timeIntervalSince(environment.clock.now()) <= Self.margin else { return auth }

        // The token goes out only once it is on record as sent, and never while
        // it may be a copy's: the record of copies is checked again here, at the
        // one place a refresh token leaves the app.
        guard LoginCopies(environment: environment).allowsRefreshing(refreshToken),
              lost.claim(home: account.home, sending: refreshToken) else { return auth }
        guard await mayAsk() else {
            lost.release(home: account.home, sent: refreshToken)
            return auth
        }
        let gate = RenewalGate.shared
        guard gate.enter(account.home) else {
            lost.release(home: account.home, sent: refreshToken)
            environment.log.log("codex \(account.home): token not refreshed while the Account is being removed")
            return auth
        }
        defer { gate.leave(account.home) }
        let answer: Answer
        switch await requestRefresh(account, refreshToken: refreshToken) {
        case .failed:
            lost.release(home: account.home, sent: refreshToken)
            return auth
        case .refused(let status):
            // Codex may have rotated the login while ours was out, which also
            // makes the server refuse the token we sent; its new login is live.
            if let stored = CodexAuth.read(home: account.home, files: environment.files),
               let storedRefresh = stored.refreshToken, !storedRefresh.isEmpty, storedRefresh != refreshToken {
                lost.release(home: account.home, sent: refreshToken)
                environment.log.log("codex \(account.home): the login was rotated by Codex meanwhile; using the stored token")
                return stored
            }
            // Retrying a refused token cannot succeed and keeps presenting a
            // spent token to the server, so it stays on record until a new login.
            lost.record(home: account.home, spent: refreshToken, received: nil, refusedStatus: status)
            environment.log.log("codex \(account.home): token refresh refused with HTTP \(status); not sending this refresh token again, run `codex login` to recover")
            return Self.expired(auth)
        case .answer(let received):
            answer = received
        }
        switch save(answer, home: account.home, spent: refreshToken) {
        case .saved(let saved):
            lost.release(home: account.home, sent: refreshToken)
            environment.log.log("codex \(account.home): token refreshed")
            return saved
        case .rotatedMeanwhile(let stored):
            lost.release(home: account.home, sent: refreshToken)
            environment.log.log("codex \(account.home): the login was rotated by Codex meanwhile; using the stored token")
            return stored
        case .lost(let why):
            environment.log.log("codex \(account.home): token rotated but NOT saved (\(why)); the stored login is now spent, run `codex login` to recover")
            lost.record(home: account.home, spent: refreshToken, received: answer.refreshToken)
            return Self.expired(auth)
        }
    }

    private static func expired(_ auth: CodexAuth) -> CodexAuth {
        CodexAuth(accessToken: "", refreshToken: auth.refreshToken, accountID: auth.accountID)
    }

    enum Saved {
        case saved(CodexAuth)
        /// Another process rotated the login while our request was out; the file
        /// already holds the live one, which must not be overwritten.
        case rotatedMeanwhile(CodexAuth)
        case lost(String)
    }

    /// Re-reads `auth.json` right before writing, so a rotation Codex made meanwhile
    /// is kept, and changes only `tokens`' rotated values and `last_refresh`.
    /// The re-read, comparison and replace happen under Codex's commit locks
    /// (`commitLocks`), so Codex cannot write in between.
    private func save(_ answer: Answer, home: String, spent: String) -> Saved {
        let path = home + "/auth.json"
        let held: [any HeldLock]
        do {
            held = try Self.commitLocks(home: home, files: environment.files, wait: lockWait)
        } catch {
            return .lost("Codex kept the lock on \(home)/auth.json (\(error))")
        }
        defer { held.forEach { $0.release() } }
        guard let data = try? environment.files.contents(atPath: path),
              var blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .lost("\(path) is missing or not JSON")
        }
        var tokens = blob["tokens"] as? [String: Any] ?? [:]
        guard tokens["refresh_token"] as? String == spent else {
            guard let stored = CodexAuth.read(home: home, files: environment.files) else { return .lost("\(path) holds no tokens") }
            return .rotatedMeanwhile(stored)
        }
        tokens["access_token"] = answer.accessToken
        if let refresh = answer.refreshToken, !refresh.isEmpty { tokens["refresh_token"] = refresh }
        if let id = answer.idToken, !id.isEmpty { tokens["id_token"] = id }
        blob["tokens"] = tokens
        blob["last_refresh"] = Self.lastRefreshFormat.string(from: environment.clock.now())
        do {
            let out = try JSONSerialization.data(withJSONObject: blob, options: [.prettyPrinted, .withoutEscapingSlashes])
            // A linked `auth.json` is written where it points: replacing the link
            // would leave the spent token in the file it points at, and give the
            // new file the link's own wide mode.
            let target = environment.files.symbolicLinkDestination(atPath: path) == nil ? path : environment.files.resolvingSymlinks(inPath: path)
            try environment.files.writeAtomically(out, toPath: target)
        } catch {
            return .lost("could not write \(path): \(error)")
        }
        return .saved(CodexAuth(accessToken: answer.accessToken, refreshToken: tokens["refresh_token"] as? String, accountID: tokens["account_id"] as? String))
    }

    /// How many locks `commitLocks` may wait for, one after the other.
    static let commitLockCount = 2

    /// The flocks Codex takes around its own re-read, comparison and write of
    /// `auth.json`, taken in a fixed order (each Codex takes one, so the order
    /// cannot deadlock with it):
    /// 1. Codex 0.177 and later: `auth.json.lock` beside the file `auth.json`
    ///    resolves to through any links (the target `foo.json` gets
    ///    `foo.json.lock`). Made, owner-only, when missing, as Codex makes it.
    /// 2. Earlier Codex: `auth.lock` in the home, never made here.
    /// Throws when one is not had within `wait`; those already had are let go.
    static func commitLocks(home: String, files: any FileSystem, wait: TimeInterval) throws -> [any HeldLock] {
        let target = files.resolvingSymlinks(inPath: home + "/auth.json")
        let newer = (target as NSString).deletingPathExtension + ".json.lock"
        var held: [any HeldLock] = []
        do {
            held.append(try files.lockCreating(atPath: newer, timeout: wait))
            if let older = try files.lockExisting(atPath: home + "/auth.lock", timeout: wait) { held.append(older) }
        } catch {
            held.forEach { $0.release() }
            throw error
        }
        return held
    }

    nonisolated(unsafe) private static let lastRefreshFormat: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()

    struct Answer {
        var accessToken: String
        var refreshToken: String?
        var idToken: String?
    }

    enum Outcome {
        case answer(Answer)
        /// HTTP 401: the server holds the refresh token expired, already used or
        /// revoked, so only a new login can renew this Account.
        case refused(Int)
        /// No usable answer (network error, another status, a wrong shape): the
        /// token may still be good and is tried again next round.
        case failed
    }

    private func requestRefresh(_ account: AccountSnapshot, refreshToken: String) async -> Outcome {
        let fields = [
            ("grant_type", "refresh_token"),
            ("client_id", Self.clientID),
            ("refresh_token", refreshToken),
        ]
        let body = fields.map { "\($0)=\(Self.formEncoded($1))" }.joined(separator: "&")
        let request = HTTPRequest(
            method: "POST",
            url: Self.url,
            headers: ["Content-Type": "application/x-www-form-urlencoded"],
            body: Data(body.utf8),
            timeout: Self.requestTimeout
        )
        let response: HTTPResponse
        do {
            response = try await environment.http.send(request)
        } catch {
            environment.log.log("codex \(account.home): token refresh failed (\(error)), trying the existing token")
            return .failed
        }
        if response.status == 401 { return .refused(response.status) }
        guard (200..<300).contains(response.status) else {
            environment.log.log("codex \(account.home): token refresh answered HTTP \(response.status), trying the existing token")
            return .failed
        }
        guard let blob = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let access = blob["access_token"] as? String, !access.isEmpty else {
            environment.log.log("codex \(account.home): token refresh returned an unexpected shape, trying the existing token")
            return .failed
        }
        return .answer(Answer(accessToken: access, refreshToken: blob["refresh_token"] as? String, idToken: blob["id_token"] as? String))
    }

    /// The `exp` claim of a JWT, or nil when the token is not one.
    static func expiry(of token: String) -> Date? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let exp = (claims["exp"] as? NSNumber)?.doubleValue else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    /// application/x-www-form-urlencoded: everything but unreserved characters is escaped.
    static func formEncoded(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
