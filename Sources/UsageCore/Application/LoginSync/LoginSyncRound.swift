import Foundation

/// Login Sync's part in one round's credential step (ADR 0006), taken on the
/// engine before the Accounts are read: the other Macs' files as last read,
/// and whether an early renewal is safe now.
struct LoginSyncRound: Sendable {
    /// The key logins are taken with; nil when this Mac may use none, and then
    /// it takes nothing and renews nothing early.
    var key: LoginSyncKey?
    /// This Mac's id; nil when the hardware UUID could not be read, and then
    /// no pass is fresh either.
    var macID: String?
    var others: [LoginSyncRecord]
    /// The last pass read the other Macs' files lately (`LoginSyncPlan.fresh`)
    /// and wrote this Mac's: where a login stands is known well enough to act on.
    var fresh: Bool
    /// This run has gone `LoginSyncPlan.settle` without a launch or a sleep.
    var settled: Bool
    /// Homes whose login comes from another Mac ("Receive login from other Macs").
    var receives: Set<String>

    struct Prepared: Sendable {
        var auth: CodexAuth
        var standing: LoginSyncStanding?
        /// `CodexTokenRefresh.refreshMargin` for this login.
        var margin: TimeInterval?
    }

    /// Before the token refresh: a login another Mac renewed since is taken
    /// into `auth.json` (`CodexAuthFile.replace`, only while it still holds the
    /// login read), then how early this one may be renewed is decided. A local
    /// copy takes no part: it is never renewed and never replaced.
    /// `mayWrite` false: nothing is written (a run that renews no logins).
    func prepare(_ account: AccountSnapshot, auth: CodexAuth, mayWrite: Bool, environment: Environment) -> Prepared {
        let receives = receives.contains(account.home)
        let unknown = Prepared(auth: auth, standing: nil, margin: LoginSyncPlan.notEarly(receives: receives))
        guard !account.isCopy, !account.isCopyUnconfirmed else { return Prepared(auth: auth, standing: nil, margin: CodexTokenRefresh.margin) }
        guard let refresh = auth.refreshToken, !refresh.isEmpty,
              let identity = account.loginIdentity,
              let line = LoginLineage(environment: environment).observe(home: account.home, identity: identity, head: LoginCopies.fingerprint(refresh)) else { return unknown }
        var auth = auth
        var survey = LoginSyncPlan.survey(of: line, among: others)
        if mayWrite, let key, let source = survey.source, let taken = take(source, with: key, into: account.home, replacing: refresh, line: line, environment: environment) {
            auth = taken
            if let newHead = taken.refreshToken.map(LoginCopies.fingerprint),
               let moved = LoginLineage(environment: environment).observe(home: account.home, identity: identity, head: newHead) {
                survey = LoginSyncPlan.survey(of: moved, among: others)
            }
        }
        // Behind or split, the token here is spent however old the read: a
        // Mac's lineage only grows.
        let standing = survey.standing
        switch standing {
        case .behind, .split: return Prepared(auth: auth, standing: standing, margin: nil)
        case .alone, .shared: break
        }
        guard fresh, let macID else { return Prepared(auth: auth, standing: standing, margin: unknown.margin) }
        let expiresIn = CodexTokenRefresh.expiry(of: auth.accessToken).map { $0.timeIntervalSince(environment.clock.now()) }
        let margin = LoginSyncPlan.refreshMargin(survey, mac: .init(id: macID, keyCheck: key?.check), receives: receives, settled: settled, expiresIn: expiresIn)
        return Prepared(auth: auth, standing: standing, margin: margin)
    }

    /// Where the login stands once the refresh is done, from the token it left.
    func standing(of account: AccountSnapshot, after auth: CodexAuth, environment: Environment) -> LoginSyncStanding? {
        guard !account.isCopy, !account.isCopyUnconfirmed,
              let refresh = auth.refreshToken, !refresh.isEmpty, let identity = account.loginIdentity,
              let line = LoginLineage(environment: environment).observe(home: account.home, identity: identity, head: LoginCopies.fingerprint(refresh)) else { return nil }
        return LoginSyncPlan.standing(of: line, among: others).standing
    }

    /// The login `source` sealed, written over `spent`; nil when it was not
    /// sealed (yet), does not open with this Mac's key, is of another account,
    /// or could not be written. A login Codex wrote meanwhile is kept and returned.
    private func take(_ source: (record: LoginSyncRecord, entry: LoginSyncEntry), with key: LoginSyncKey, into home: String, replacing spent: String, line: LoginLineage.Line, environment: Environment) -> CodexAuth? {
        let name = source.record.macName
        guard let sealed = source.entry.sealed else {
            environment.log.log("login sync: \(home) is behind \(name), which has not shared its login yet")
            return nil
        }
        guard let login = LoginSeal.open(sealed, key: key, macID: source.record.macID, identity: source.entry.identity, head: source.entry.head) else {
            environment.log.log("login sync: \(home): the login \(name) shared does not open with this Mac's key")
            return nil
        }
        guard LoginIdentity.codex(idToken: login.idToken) == line.identity else {
            environment.log.log("login sync: \(home): the login \(name) shared is of another account, not taken")
            return nil
        }
        let gate = RenewalGate.shared
        guard gate.enter(home) else {
            environment.log.log("login sync: \(home): not taken while the Account is being removed")
            return nil
        }
        defer { gate.leave(home) }
        let lastRefresh = login.lastRefresh ?? CodexAuthFile.lastRefreshText(environment.clock.now())
        switch CodexAuthFile(environment: environment).replace(home: home, basedOn: spent, tokens: login.tokenFields, lastRefresh: lastRefresh) {
        case .replaced(let taken):
            environment.log.log("login sync: \(home): took the login \(name) renewed")
            return taken
        case .changedMeanwhile(let stored):
            environment.log.log("login sync: \(home): Codex wrote a login meanwhile; keeping it")
            return stored
        case .failed(let why):
            environment.log.log("login sync: \(home): could not take the login \(name) renewed (\(why))")
            return nil
        }
    }
}
