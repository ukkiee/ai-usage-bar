import Foundation

/// One Codex Account's limit read: the request, and what the account looks like
/// afterwards. A failure keeps the previous reading and records why.
struct CodexUsageReader {
    let environment: Environment

    func read(_ account: AccountSnapshot, auth: CodexAuth) async -> AccountSnapshot {
        var account = account
        let now = environment.clock.now()
        guard !auth.accessToken.isEmpty else {
            account.problem = .loginExpired
            return account
        }
        let response: HTTPResponse
        do {
            response = try await environment.http.send(CodexUsage.request(auth: auth))
        } catch {
            environment.log.log("codex \(account.home): usage request failed: \(error)")
            account.problem = .connectionFailed
            return account
        }
        if response.status == 401 {
            account.problem = .loginExpired
            return account
        }
        guard (200..<300).contains(response.status) else {
            environment.log.log("codex \(account.home): usage answered HTTP \(response.status)")
            account.problem = .connectionFailed
            return account
        }
        switch CodexUsage.parse(response.body, now: now, log: environment.log) {
        case .answer(let answer):
            account.reading = ReadingRules.carryForwardResets(answer.reading, stored: account.reading, now: now)
            account.email = answer.email ?? account.email
            account.resetCredits = answer.resetCredits
            account.problem = nil
        case .unreadable(let why):
            environment.log.log("codex \(account.home): usage answer unreadable (\(why)), keeping the previous reading")
            account.problem = .unreadableResponse
        }
        return account
    }
}
