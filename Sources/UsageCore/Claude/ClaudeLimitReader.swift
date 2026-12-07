import Foundation

/// One Claude Account's limit read: the request, and what the account looks like
/// afterwards. A failure keeps the previous reading and records why.
struct ClaudeLimitReader {
    let environment: Environment

    func read(_ account: AccountSnapshot, credential: ClaudeCredentialLookup) async -> AccountSnapshot {
        var account = account
        let now = environment.clock.now()
        let oauth: ClaudeOAuth
        switch credential {
        case .found(let found):
            oauth = found
        case .absent:
            account.problem = .loginExpired
            return account
        case .blocked:
            account.problem = .connectionFailed
            return account
        }
        guard oauth.isValid(at: now) else {
            account.problem = .loginExpired
            return account
        }

        let response: HTTPResponse
        do {
            response = try await environment.http.send(ClaudeUsage.request(accessToken: oauth.accessToken))
        } catch {
            environment.log.log("claude \(account.home): usage request failed: \(error)")
            account.problem = .connectionFailed
            return account
        }
        if response.status == 401 {
            account.problem = .loginExpired
            return account
        }
        guard (200..<300).contains(response.status) else {
            environment.log.log("claude \(account.home): usage answered HTTP \(response.status)")
            account.problem = .connectionFailed
            return account
        }
        switch ClaudeUsage.parse(response.body, plan: oauth.planName, now: now, log: environment.log) {
        case .reading(let reading):
            account.reading = ReadingRules.carryForwardResets(reading, stored: account.reading, now: now)
            account.problem = nil
        case .unreadable(let why):
            environment.log.log("claude \(account.home): usage answer unreadable (\(why)), keeping the previous reading")
            account.problem = .unreadableResponse
        }
        return account
    }
}
