import CryptoKit
import Foundation

/// Who a login belongs to, the same on every Mac (Login Identity, ADR 0005): the
/// Provider, its user id and the organization or workspace of the login, all
/// from local login files. Kept only as a SHA-256, which is all a Mac Ledger
/// carries. Not the email: one email can hold a personal and a team login.
enum LoginIdentity {
    static func make(_ provider: Provider, user: String, workspace: String) -> String {
        let text = "ai-usage-bar login identity 1\n" + provider.rawValue + "\n" + user + "\n" + workspace
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Claude: `accountUuid` and `organizationUuid` of `oauthAccount` in `.claude.json`.
    static func claude(oauthAccount: [String: Any]) -> String? {
        guard let user = text(oauthAccount["accountUuid"]), let organization = text(oauthAccount["organizationUuid"]) else { return nil }
        return make(.claude, user: user, workspace: organization)
    }

    /// Codex: `chatgpt_user_id` and `chatgpt_account_id` in the claims of the
    /// `auth.json` id token. The token is decoded, never checked or kept: it
    /// only says which login this folder holds.
    static func codex(home: String, files: any FileSystem) -> String? {
        guard let data = try? files.contents(atPath: home + "/auth.json"),
              let blob = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let idToken = (blob["tokens"] as? [String: Any])?["id_token"] as? String else { return nil }
        return codex(idToken: idToken)
    }

    /// The same from an id token alone, as a login another Mac sealed carries it.
    static func codex(idToken: String) -> String? {
        let parts = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let payload = base64URL(parts[1]),
              let claims = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let auth = claims["https://api.openai.com/auth"] as? [String: Any],
              let user = text(auth["chatgpt_user_id"]), let workspace = text(auth["chatgpt_account_id"]) else { return nil }
        return make(.codex, user: user, workspace: workspace)
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    private static func base64URL(_ part: Substring) -> Data? {
        var text = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text)
    }
}
