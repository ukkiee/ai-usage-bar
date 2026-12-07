import Foundation
@testable import UsageCore

/// Account folders on the fake machine. Every login gets its own refresh token
/// unless a test asks for a shared one, since a shared token marks a copy.
extension FakeMachine {
    func path(_ folder: String) -> String { home + "/" + folder }

    /// A Claude home whose login sits in its `.credentials.json`.
    func makeClaudeAccount(_ folder: String, token: String? = nil, refreshToken: String? = nil, expiresAtMs: Double = 4_000_000_000_000) {
        let token = token ?? folder + "-token"
        makeClaudeHome(fileCredential: Claude.oauth(token: token, refreshToken: refreshToken ?? token + "-refresh", expiresAtMs: expiresAtMs), at: path(folder))
    }

    /// A Claude home whose login is only in the Keychain, under the item name
    /// Claude Code derives from the folder's path.
    func makeKeychainClaudeAccount(_ folder: String, token: String? = nil, refreshToken: String? = nil) {
        let token = token ?? folder + "-token"
        makeClaudeHome(at: path(folder))
        let service = ClaudeKeychainService.name(home: path(folder), homeDirectory: home)
        keychainCredential(Claude.oauth(token: token, refreshToken: refreshToken ?? token + "-refresh", expiresAtMs: 4_000_000_000_000), service: service)
    }

    /// A Codex home with an `auth.json` shaped like the measured one.
    func makeCodexAccount(_ folder: String, token: String? = nil, refreshToken: String? = nil, accountID: String? = nil) {
        let token = token ?? folder + "-token"
        try! FileManager.default.createDirectory(atPath: path(folder), withIntermediateDirectories: true)
        writeJSON(Codex.auth(token: token, refreshToken: refreshToken ?? token + "-refresh", accountID: accountID ?? folder + "-account"), to: path(folder) + "/auth.json")
    }

    func makeFolder(_ folder: String) {
        try! FileManager.default.createDirectory(atPath: path(folder), withIntermediateDirectories: true)
    }

    func symlink(_ folder: String, to target: String) {
        try! FileManager.default.createSymbolicLink(atPath: path(folder), withDestinationPath: target)
    }

    func restore() async -> Snapshot {
        await UsageEngine(environment: environment).restore()
    }
}

enum Codex {
    static let usageURL = "https://chatgpt.com/backend-api/wham/usage"

    /// An unsigned JWT whose payload carries `exp`; `tag` tells tokens apart.
    static func jwt(exp: Double, tag: String) -> String {
        func part(_ object: [String: Any]) -> String {
            try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return part(["alg": "none"]) + "." + part(["exp": exp, "tag": tag]) + ".sig"
    }

    /// The measured `auth.json` shape with recognisable token values.
    static func auth(token: String, refreshToken: String, accountID: String?) -> [String: Any] {
        var auth = Fixture.json("codex-auth-shape.json")
        var tokens = auth["tokens"] as! [String: Any]
        tokens["access_token"] = token
        tokens["refresh_token"] = refreshToken
        tokens["account_id"] = accountID ?? NSNull()
        auth["tokens"] = tokens
        return auth
    }
}
