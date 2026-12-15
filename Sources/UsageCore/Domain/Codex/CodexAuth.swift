import Foundation

/// The part of a Codex home's `auth.json` the app reads. Its `tokens` object is
/// what makes a folder a Codex login.
public struct CodexAuth: Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var accountID: String?

    public init(accessToken: String, refreshToken: String? = nil, accountID: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.accountID = accountID
    }

    /// nil when there is no `auth.json`, it is not JSON, or it holds no `tokens`
    /// object (an API-key login, or another app's folder).
    static func read(home: String, files: any FileSystem) -> CodexAuth? {
        guard let data = try? files.contents(atPath: home + "/auth.json"),
              let blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tokens = blob["tokens"] as? [String: Any] else { return nil }
        return CodexAuth(
            accessToken: tokens["access_token"] as? String ?? "",
            refreshToken: tokens["refresh_token"] as? String,
            accountID: tokens["account_id"] as? String
        )
    }
}
