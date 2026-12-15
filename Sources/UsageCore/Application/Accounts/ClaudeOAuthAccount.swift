import Foundation

/// A Claude Account's `oauthAccount` in `.claude.json`: its email, and its
/// Login Identity. The Default Account's file sits beside its folder
/// (`~/.claude.json`, not `~/.claude/.claude.json`); any other Account's is
/// inside its own folder. One read for both: the file can run to megabytes.
enum ClaudeOAuthAccount {
    static func read(_ found: FoundAccount, environment: Environment) -> (email: String?, loginIdentity: String?) {
        let path = found.isDefault ? environment.homeDirectory + "/.claude.json" : found.home + "/.claude.json"
        guard let data = try? environment.files.contents(atPath: path),
              let blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = blob["oauthAccount"] as? [String: Any] else { return (nil, nil) }
        let email = (oauth["emailAddress"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (email, LoginIdentity.claude(oauthAccount: oauth))
    }
}
