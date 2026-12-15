import Foundation

/// Codex's Reset Credit list and claim. Private endpoints: their shape comes
/// from the clients that call them, not from a measured answer.
enum CodexResetCredits {
    static let listURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!
    static let consumeURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume")!

    /// The usage request's headers and the Codex desktop client's, which the
    /// endpoint is said to expect.
    static func listRequest(auth: CodexAuth) -> HTTPRequest {
        var request = CodexUsage.request(auth: auth)
        request.url = listURL
        request.headers["Accept"] = "application/json"
        request.headers["OpenAI-Beta"] = "codex-1"
        request.headers["originator"] = "Codex Desktop"
        return request
    }

    static func consumeRequest(auth: CodexAuth, creditID: String, requestID: String) -> HTTPRequest {
        var request = listRequest(auth: auth)
        request.method = "POST"
        request.url = consumeURL
        request.headers["Content-Type"] = "application/json"
        request.body = try? JSONSerialization.data(withJSONObject: ["redeem_request_id": requestID, "credit_id": creditID], options: [.sortedKeys])
        request.timeout = ResetClaimRules.timeout
        return request
    }

    /// What Codex refuses to send before it goes out: an empty id.
    static func isSendable(creditID: String, requestID: String) -> Bool {
        !creditID.isEmpty && !requestID.isEmpty
    }

    /// The credits that are `available`, soonest expiry first; nil for an
    /// answer we cannot read. A credit whose expiry is not a moment is left
    /// out: whether it is still good cannot be told.
    static func parseList(_ data: Data, log: any LogSink) -> [ResetCreditItem]? {
        guard let body = ResetClaimRules.object(data), let credits = body["credits"] as? [Any] else { return nil }
        var items: [ResetCreditItem] = []
        for case let credit as [String: Any] in credits {
            guard credit["status"] as? String == "available", let id = credit["id"] as? String, !id.isEmpty else { continue }
            let expiry: Date?
            switch credit["expires_at"] {
            case nil, is NSNull:
                expiry = nil
            case let text as String:
                guard let moment = ClaudeUsage.isoDate(text) else {
                    log.log("codex: reset credit expiry \(text) is not a moment, credit left out")
                    continue
                }
                expiry = moment
            default:
                log.log("codex: reset credit expiry is not a moment, credit left out")
                continue
            }
            items.append(ResetCreditItem(id: id, kind: .full, expiresAt: expiry))
        }
        return ResetCreditItem.sorted(items)
    }

    /// Every result comes as a 2xx with a `code`.
    static func outcome(_ response: HTTPResponse) -> ResetClaimOutcome {
        if let outcome = ResetClaimRules.outcome(status: response.status) { return outcome }
        switch ResetClaimRules.object(response.body)?["code"] as? String {
        case "reset", "already_redeemed": return .claimed
        case "nothing_to_reset": return .nothingToReset
        case "no_credit": return .noLongerAvailable
        default: return .unknown
        }
    }
}
