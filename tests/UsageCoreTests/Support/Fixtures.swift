import Foundation

enum Fixture {
    static func data(_ name: String) -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
        return try! Data(contentsOf: url)
    }

    /// The response body inside a captured sample (`{capturedAt, status, body}`).
    static func capturedBody(_ name: String) -> Data {
        let sample = try! JSONSerialization.jsonObject(with: data(name)) as! [String: Any]
        return try! JSONSerialization.data(withJSONObject: sample["body"]!)
    }

    static func json(_ name: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: data(name)) as! [String: Any]
    }

    static func body(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }
}

enum Claude {
    static let usageURL = "https://api.anthropic.com/api/oauth/usage"

    /// `claudeAiOauth` from the measured credential shape, with a token we can
    /// recognise in the Authorization header and an expiry after the sample moment.
    static func oauth(token: String = "sample-token", refreshToken: String? = nil, expiresAtMs: Double = 1_796_130_071_781) -> [String: Any] {
        var oauth = Fixture.json("claude-credentials-shape.json")["claudeAiOauth"] as! [String: Any]
        oauth["accessToken"] = token
        if let refreshToken { oauth["refreshToken"] = refreshToken }
        oauth["expiresAt"] = expiresAtMs
        return oauth
    }
}
