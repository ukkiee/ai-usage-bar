import Foundation

/// A Claude Account's email, from `oauthAccount.emailAddress` in `.claude.json`.
/// The Default Account's file sits beside its folder (`~/.claude.json`, not
/// `~/.claude/.claude.json`); any other Account's is inside its own folder.
enum ClaudeAccountEmail {
    static func read(_ found: FoundAccount, environment: Environment) -> String? {
        let path = found.isDefault ? environment.homeDirectory + "/.claude.json" : found.home + "/.claude.json"
        guard let data = try? environment.files.contents(atPath: path),
              let blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let email = (blob["oauthAccount"] as? [String: Any])?["emailAddress"] as? String,
              !email.isEmpty else { return nil }
        return email
    }
}
