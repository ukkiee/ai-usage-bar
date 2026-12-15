import Foundation

/// Claude's Reset Credits ("cedar_ember" grants): their read, the organization
/// a claim is addressed to, and the claim. Private endpoints that answer only
/// a client that names itself Claude Code; their shape comes from the clients
/// that call them, not from a measured answer.
enum ClaudeResetGrants {
    static let url = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!
    static let profileURL = URL(string: "https://api.anthropic.com/api/oauth/profile")!

    static func userAgent(version: String) -> String { "claude-cli/\(version) (external, cli)" }

    /// The usage request's headers with Claude Code's User-Agent.
    static func request(accessToken: String, version: String) -> HTTPRequest {
        var request = ClaudeUsage.request(accessToken: accessToken)
        request.url = url
        request.headers["User-Agent"] = userAgent(version: version)
        return request
    }

    static func profileRequest(accessToken: String, version: String) -> HTTPRequest {
        var request = request(accessToken: accessToken, version: version)
        request.url = profileURL
        return request
    }

    /// nil for an organization id that cannot stand in a URL path as it is.
    static func claimRequest(accessToken: String, version: String, organization: String, grantID: String, requestID: String) -> HTTPRequest? {
        guard isOrganization(organization),
              let target = URL(string: "https://api.anthropic.com/api/organizations/\(organization)/reset_rate_limits") else { return nil }
        var request = request(accessToken: accessToken, version: version)
        request.method = "POST"
        request.url = target
        request.body = try? JSONSerialization.data(withJSONObject: ["program": "cedar_ember", "grant_id": grantID, "request_id": requestID], options: [.sortedKeys])
        request.timeout = ResetClaimRules.timeout
        return request
    }

    /// `^[a-z0-9_-]{1,40}$`, checked before a claim goes out.
    static func isGrantID(_ id: String) -> Bool {
        ResetClaimRules.isToken(id, limit: 40) { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }
    }

    /// `^[A-Za-z0-9_-]{1,64}$`, checked before a claim goes out.
    static func isRequestID(_ id: String) -> Bool {
        ResetClaimRules.isToken(id, limit: 64) {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
    }

    static func isOrganization(_ id: String) -> Bool {
        ResetClaimRules.isToken(id, limit: 64) {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
    }

    /// The grants that can be spent now or later, in row order; empty when
    /// Claude says the Account is not eligible. nil when the count is not
    /// known: no `cedar_ember` block, an answer we cannot read, or a grant
    /// without its `id` or `resets_left` (the whole block is dropped then).
    /// A grant that has ended, has not started yet, or whose end is not a
    /// moment we can read is left out.
    static func parse(_ data: Data, now: Date, log: any LogSink) -> [ResetCreditItem]? {
        guard let body = ResetClaimRules.object(data), let block = body["cedar_ember"] as? [String: Any] else { return nil }
        switch ResetClaimRules.flag(block["eligible"]) {
        case false?: return []
        case true?: break
        case nil: return nil
        }
        guard let grants = block["grants"] as? [Any] else { return nil }
        var items: [ResetCreditItem] = []
        for raw in grants {
            guard let grant = raw as? [String: Any], let id = grant["id"] as? String, !id.isEmpty,
                  let left = ClaudeUsage.integer(grant["resets_left"]) else {
                log.log("claude: reset grants block has a malformed grant; ignoring the block")
                return nil
            }
            guard left >= 1 else { continue }
            guard let ends = moment(grant["ends_at"], field: "ends_at", log: log) else { continue }
            if let end = ends, end <= now { continue }
            guard let starts = moment(grant["starts_at"], field: "starts_at", log: log) else { continue }
            if let start = starts, start > now { continue }
            let clears = (grant["clears"] as? [Any])?.compactMap { $0 as? String } ?? []
            items.append(ResetCreditItem(
                id: id,
                kind: kind(grant, clears: clears),
                count: left,
                expiresAt: ends,
                isUsable: ResetClaimRules.flag(grant["usable_now"]) == true && ResetClaimRules.flag(grant["paused"]) != true,
                clears: clears
            ))
        }
        return ResetCreditItem.sorted(items)
    }

    /// .some(nil) for no moment at all, nil for one we cannot read.
    private static func moment(_ value: Any?, field: String, log: any LogSink) -> Date?? {
        switch value {
        case nil, is NSNull:
            return .some(nil)
        case let text as String:
            if let date = ClaudeUsage.isoDate(text) { return .some(date) }
            fallthrough
        default:
            log.log("claude: reset grant \(field) is not a moment, grant left out")
            return nil
        }
    }

    /// As Claude Code decides it. `label` never names the kind.
    static func kind(_ grant: [String: Any], clears: [String]) -> ResetCreditKind {
        if ResetClaimRules.flag(grant["gives_back_weekly"]) == true { return .fable }
        switch grant["type"] as? String {
        case "session": return .session
        case "weekly": return .weekly
        case "full": return .full
        default: break
        }
        if !clears.isEmpty, clears.allSatisfy({ $0 == "five_hour" }) { return .session }
        if !clears.isEmpty, !clears.contains("five_hour") { return .weekly }
        return .full
    }

    /// `organization.uuid` of the profile answer.
    static func organization(_ data: Data) -> String? {
        guard let id = (ResetClaimRules.object(data)?["organization"] as? [String: Any])?["uuid"] as? String,
              isOrganization(id) else { return nil }
        return id
    }

    /// The result comes as a 2xx with a `result`, and `unavailable` says why in `reason`.
    static func outcome(_ response: HTTPResponse) -> ResetClaimOutcome {
        if let outcome = ResetClaimRules.outcome(status: response.status) { return outcome }
        guard let body = ResetClaimRules.object(response.body), var result = body["result"] as? String else { return .unknown }
        if result == "unavailable" { result = body["reason"] as? String ?? "" }
        switch result {
        case "reset", "already_used": return .claimed
        case "not_limited": return .nothingToReset
        case "ineligible", "no_grant", "unknown_grant": return .noLongerAvailable
        case "not_next_grant": return .otherFirst
        case "cooldown", "paused", "low_priority_active": return .notNow
        default: return .unknown
        }
    }
}
