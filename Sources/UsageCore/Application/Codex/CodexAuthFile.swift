import Foundation

/// The app's writes to a Codex home's `auth.json`: a token refresh it made, and
/// a login another Mac renewed (Login Sync). Both re-read the file under Codex's
/// commit locks and replace it only while it still holds the refresh token the
/// write is based on, so a login Codex wrote meanwhile is never overwritten.
struct CodexAuthFile {
    let environment: Environment
    var lockWait: TimeInterval = CodexTokenRefresh.defaultLockWait

    enum Replaced: Equatable {
        case replaced(CodexAuth)
        /// The file no longer holds the refresh token the write was based on.
        case changedMeanwhile(CodexAuth)
        case failed(String)
    }

    /// Sets `tokens`' given values and `last_refresh`, keeping every other field.
    /// A linked `auth.json` is written where it points.
    func replace(home: String, basedOn refreshToken: String, tokens new: [String: String], lastRefresh: String) -> Replaced {
        let path = home + "/auth.json"
        let held: [any HeldLock]
        do {
            held = try Self.commitLocks(home: home, files: environment.files, wait: lockWait)
        } catch {
            return .failed("Codex kept the lock on \(path) (\(error))")
        }
        defer { held.forEach { $0.release() } }
        guard let data = try? environment.files.contents(atPath: path),
              var blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failed("\(path) is missing or not JSON")
        }
        var tokens = blob["tokens"] as? [String: Any] ?? [:]
        guard tokens["refresh_token"] as? String == refreshToken else {
            guard let stored = CodexAuth.read(home: home, files: environment.files) else { return .failed("\(path) holds no tokens") }
            return .changedMeanwhile(stored)
        }
        for (field, value) in new { tokens[field] = value }
        blob["tokens"] = tokens
        blob["last_refresh"] = lastRefresh
        do {
            let out = try JSONSerialization.data(withJSONObject: blob, options: [.prettyPrinted, .withoutEscapingSlashes])
            // Replacing the link itself would leave the old token in the file it
            // points at, and give the new file the link's own wide mode.
            let target = environment.files.symbolicLinkDestination(atPath: path) == nil ? path : environment.files.resolvingSymlinks(inPath: path)
            try environment.files.writeAtomically(out, toPath: target)
        } catch {
            return .failed("could not write \(path): \(error)")
        }
        return .replaced(CodexAuth(accessToken: tokens["access_token"] as? String ?? "", refreshToken: tokens["refresh_token"] as? String, accountID: tokens["account_id"] as? String))
    }

    static let asideName = "auth.json.before-login"

    /// Before "Sign In Again" of a login another Mac holds too (Login Sync): `codex
    /// login` revokes the login it finds before it starts, which would end it
    /// on that Mac as well, so `auth.json` is moved aside first. nil when it is
    /// aside or there was none; else why the login must not start.
    func setAside(home: String) -> String? {
        let path = home + "/auth.json"
        guard environment.files.mayExist(atPath: path) else { return nil }
        do {
            let held = try Self.commitLocks(home: home, files: environment.files, wait: lockWait)
            defer { held.forEach { $0.release() } }
            try environment.files.rename(atPath: path, toPath: home + "/" + Self.asideName)
            environment.log.log("codex \(home): auth.json set aside before the login, so the login another Mac holds is not revoked")
            return nil
        } catch {
            environment.log.log("codex \(home): could not set auth.json aside (\(error)); login not started")
            return Self.notSetAside
        }
    }

    static var notSetAside: String { localized("다른 Mac과 공유 중인 로그인을 옮기지 못해 로그인을 시작하지 않았어요. 그대로 로그인하면 다른 Mac의 로그인도 끊겨요.", en: "Couldn't set aside the login shared with another Mac, so sign-in didn't start. Signing in anyway would end the other Mac's login too.") }

    /// After a login that left no `auth.json`: the one set aside goes back.
    func bringBack(home: String) {
        let path = home + "/auth.json", aside = home + "/" + Self.asideName
        guard !environment.files.mayExist(atPath: path), environment.files.mayExist(atPath: aside) else { return }
        do {
            try environment.files.rename(atPath: aside, toPath: path)
        } catch {
            environment.log.log("codex \(home): could not put the login set aside back (\(error)); it is in \(Self.asideName)")
        }
    }

    /// The token fields a login carries, as `auth.json` holds them now; nil when
    /// the file cannot be read or holds no refresh token.
    static func tokens(home: String, files: any FileSystem) -> [String: String]? {
        guard let data = try? files.contents(atPath: home + "/auth.json"),
              let blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tokens = blob["tokens"] as? [String: Any],
              let refresh = tokens["refresh_token"] as? String, !refresh.isEmpty else { return nil }
        var out: [String: String] = [:]
        for field in ["access_token", "refresh_token", "id_token", "account_id"] {
            if let value = tokens[field] as? String { out[field] = value }
        }
        if let last = blob["last_refresh"] as? String { out["last_refresh"] = last }
        return out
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

    static func lastRefreshText(_ date: Date) -> String {
        lastRefreshFormat.string(from: date)
    }

    nonisolated(unsafe) private static let lastRefreshFormat: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()
}
