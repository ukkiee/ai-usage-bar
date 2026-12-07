import Foundation
@testable import UsageCore

/// The Reset Credit endpoints (spec 4.15) and a fake `claude` to take a version from.
enum Credits {
    static let codexList = "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits"
    static let codexConsume = codexList + "/consume"
    static let claudeGrants = "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1"
    static let claudeProfile = "https://api.anthropic.com/api/oauth/profile"
    static let organization = "0a1b2c3d-0000-4000-8000-00000000abcd"
    static let claudeClaim = "https://api.anthropic.com/api/organizations/\(organization)/reset_rate_limits"

    static func json(_ text: String) -> Data { Data(text.utf8) }

    static var profile: Data { json(#"{"account":{"uuid":"acct"},"organization":{"uuid":"\#(organization)","name":"<str 8>"}}"#) }

    /// The body of a request as an object.
    static func body(_ request: HTTPRequest?) -> [String: String] {
        guard let data = request?.body else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: String] ?? [:]
    }

    static func isLowercaseUUID(_ text: String) -> Bool {
        UUID(uuidString: text) != nil && text == text.lowercased() && text.count == 36
    }
}

extension FakeMachine {
    /// `claude` in ~/.local/bin that prints its version the way 2.1.334 does.
    func installClaude(version: String = "2.1.334") {
        let bin = home + "/.local/bin"
        try! FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin + "/claude", contents: Data("#!/bin/sh\n".utf8))
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/claude")
        processes.handler = { request in
            guard request.arguments == ["--version"] else { return ProcessResult(exitCode: 1, stdout: Data()) }
            return ProcessResult(exitCode: 0, stdout: Data("\(version) (Claude Code)\n".utf8))
        }
    }

    func requests(to url: String) -> [HTTPRequest] {
        http.requests.filter { $0.url.absoluteString == url }
    }

    var versionRuns: Int { processes.runs.filter { $0.arguments == ["--version"] }.count }

    var claimsFile: String { state + "/reset-claims.json" }

    /// `reset-claims.json` as entries, keyed by request id.
    var claimEntries: [String: [String: Any]] {
        guard let data = FileManager.default.contents(atPath: claimsFile),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.compactMapValues { $0 as? [String: Any] }
    }

    func hide(_ folder: String) throws {
        try SettingsStore(environment: environment).update { $0.accounts[path(folder), default: AccountSettings()].isHidden = true }
    }

    func panel(_ snapshot: Snapshot) -> PanelModel {
        PanelModel(snapshot: snapshot, now: clock.now(), timeZone: environment.timeZone)
    }

    func setPermissions(_ mode: Int, _ path: String) {
        try! FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }
}
