import Foundation

/// One claim of one Reset Credit, in the order that keeps a credit from being
/// spent twice: the request id is on disk before the claim is sent, a claim
/// with no known result keeps its id for the next press, and nothing here
/// sends a second request on its own. Which login, owner and credit a claim
/// may go out for is the engine's to decide (\`UsageEngine.claim\`); this only
/// takes the id and sends.
struct ResetCreditClaim {
    let environment: Environment

    /// How a claim went: its outcome, the request id it took, and whether the
    /// claim request went out.
    struct Sent {
        var outcome: ResetClaimOutcome
        var requestID: String?
        var wasSent = false
    }

    enum Taken {
        case id(String)
        case outcome(ResetClaimOutcome)
    }

    /// The id the claim goes out under, on disk before this returns. "Check Again"
    /// (\`recheck\`) sends its own id and only while it is on disk for this
    /// owner's credit: gone means another folder or run has its result
    /// already. Only a "Use" may take a new id. \`owner\` is Claude's
    /// organization or Codex's account id.
    func take(owner: String, service: Provider, credit: String, recheck: String?, home: String) -> Taken {
        let claims = ResetClaims(environment: environment)
        guard let recheck else {
            return claims.requestID(owner: owner, service: service, credit: credit).map(Taken.id) ?? .outcome(.notSent)
        }
        switch claims.holds(recheck, owner: owner, service: service, credit: credit) {
        case true?:
            return .id(recheck)
        case false?:
            environment.log.log("\(home): the claim to check again has a known result already; nothing is sent")
            return .outcome(.alreadySettled)
        case nil:
            return .outcome(.notSent)
        }
    }

    /// \`mayAsk\` is asked right before the request, with nothing awaited
    /// between it and the request: false when the Account is hidden by now.
    func codex(home: String, auth: CodexAuth, creditID: String, requestID: String, mayAsk: () async -> Bool) async -> Sent {
        guard !auth.accessToken.isEmpty, CodexResetCredits.isSendable(creditID: creditID, requestID: requestID), await mayAsk() else {
            return Sent(outcome: .notSent, requestID: requestID)
        }
        let outcome = await send(CodexResetCredits.consumeRequest(auth: auth, creditID: creditID, requestID: requestID), home: home, read: CodexResetCredits.outcome)
        if outcome.settles { ResetClaims(environment: environment).settle(requestID) }
        return Sent(outcome: outcome, requestID: requestID, wasSent: true)
    }

    /// \`organization\` is the one the login's profile named, which owns the
    /// request id and is what the claim is addressed to.
    func claude(home: String, oauth: ClaudeOAuth, version: String, organization: String, grantID: String, requestID: String, mayAsk: () async -> Bool) async -> Sent {
        guard oauth.isValid(at: environment.clock.now()), ClaudeResetGrants.isGrantID(grantID), ClaudeResetGrants.isOrganization(organization),
              ClaudeResetGrants.isRequestID(requestID),
              let request = ClaudeResetGrants.claimRequest(accessToken: oauth.accessToken, version: version, organization: organization, grantID: grantID, requestID: requestID),
              await mayAsk() else {
            return Sent(outcome: .notSent, requestID: requestID)
        }
        let outcome = await send(request, home: home, read: ClaudeResetGrants.outcome)
        if outcome.settles { ResetClaims(environment: environment).settle(requestID) }
        return Sent(outcome: outcome, requestID: requestID, wasSent: true)
    }

    /// No answer at all (a transport error, the time limit) leaves open
    /// whether the claim landed.
    private func send(_ request: HTTPRequest, home: String, read: (HTTPResponse) -> ResetClaimOutcome) async -> ResetClaimOutcome {
        do {
            let response = try await environment.http.send(request)
            let outcome = read(response)
            environment.log.log("\(home): reset claim answered HTTP \(response.status): \(outcome)")
            return outcome
        } catch {
            environment.log.log("\(home): reset claim got no answer (\(error)); its request id is kept")
            return .unknown
        }
    }
}

/// The reads behind the Reset Credit rows.
enum ResetCreditReads {
    static func codexList(auth: CodexAuth, environment: Environment) async -> [ResetCreditItem]? {
        guard !auth.accessToken.isEmpty else { return nil }
        do {
            let response = try await environment.http.send(CodexResetCredits.listRequest(auth: auth))
            guard (200..<300).contains(response.status) else {
                environment.log.log("codex: reset credit list answered HTTP \(response.status)")
                return nil
            }
            return CodexResetCredits.parseList(response.body, log: environment.log)
        } catch {
            environment.log.log("codex: reset credit list request failed: \(error)")
            return nil
        }
    }

    /// The organization a Claude login belongs to, from its profile: it owns
    /// the login's request ids and is what a claim is addressed to. nil when
    /// the profile cannot be read, 401 and 403 included: no claim goes out
    /// then, and whether the login has expired is the usage read's to say.
    static func claudeOrganization(oauth: ClaudeOAuth, version: String, environment: Environment) async -> String? {
        do {
            let response = try await environment.http.send(ClaudeResetGrants.profileRequest(accessToken: oauth.accessToken, version: version))
            guard (200..<300).contains(response.status) else {
                environment.log.log("claude: profile answered HTTP \(response.status)")
                return nil
            }
            guard let organization = ClaudeResetGrants.organization(response.body), ClaudeResetGrants.isOrganization(organization) else {
                environment.log.log("claude: the profile names no organization")
                return nil
            }
            return organization
        } catch {
            environment.log.log("claude: profile request failed: \(error)")
            return nil
        }
    }

    static func claudeGrants(oauth: ClaudeOAuth, version: String, environment: Environment) async -> [ResetCreditItem]? {
        do {
            let response = try await environment.http.send(ClaudeResetGrants.request(accessToken: oauth.accessToken, version: version))
            guard (200..<300).contains(response.status) else {
                environment.log.log("claude: reset grants answered HTTP \(response.status)")
                return nil
            }
            return ClaudeResetGrants.parse(response.body, now: environment.clock.now(), log: environment.log)
        } catch {
            environment.log.log("claude: reset grants request failed: \(error)")
            return nil
        }
    }
}
