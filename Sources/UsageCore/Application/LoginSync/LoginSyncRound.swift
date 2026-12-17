import Foundation

/// Login Sync's part in one round's credential step (ADR 0006, ADR 0011), taken
/// on the engine before the Accounts are read: the other Macs' files as last
/// read, and whether an early renewal is safe now.
struct LoginSyncRound: Sendable {
    /// The consent to Sync of each Login Identity, the latest this Mac has
    /// seen (`LoginSyncState.consents`). Each login goes by its own: with none,
    /// nothing is taken; off, a login sealed for this Mac before it was taken
    /// back is still taken, and nothing is renewed early.
    var consents: [String: LoginSyncConsentMark]
    /// The consent kept here did not read (`LoginSyncState.consentUnread`): a
    /// Login Identity missing from `consents` is then not "never".
    var consentUnread = false
    /// This Mac's id; nil when the hardware UUID could not be read, and then
    /// no pass is fresh either.
    var macID: String?
    var others: [LoginSyncRecord]
    /// Other Macs whose file the last pass could not read as it is now (`LoginSyncState.unread`).
    var unread: Set<String> = []
    /// The last pass read the other Macs' files lately (`LoginSyncPlan.fresh`)
    /// and wrote this Mac's: where a login stands is known well enough to act on.
    var fresh: Bool
    /// This run has gone `LoginSyncPlan.settle` without a launch or a sleep.
    var settled: Bool

    struct Prepared: Sendable {
        var auth: CodexAuth
        var standing: LoginSyncStanding?
        /// `CodexTokenRefresh.refreshMargin` for this login.
        var margin: TimeInterval?
        /// Keeps the key of the token a renewal brings before `auth.json` is
        /// written (`CodexTokenRefresh.beforeSave`); nil when the login takes no part.
        var keepKey: (@Sendable (String) -> Bool)?
    }

    /// Before the token refresh: the key of this login's token is kept, a login
    /// another Mac renewed since is taken into `auth.json` (`CodexAuthFile.replace`,
    /// only while it still holds the login read), then how early this one may
    /// be renewed is decided. A local copy takes no part: it is never renewed
    /// and never replaced. `mayWrite` false: nothing is written (a run that renews no logins).
    func prepare(_ account: AccountSnapshot, auth: CodexAuth, mayWrite: Bool, environment: Environment) -> Prepared {
        // Neither a copy nor a login without a refresh token is ever renewed
        // (`CodexTokenRefresh.resolve`).
        let untouched = Prepared(auth: auth, standing: nil, margin: CodexTokenRefresh.margin)
        guard !account.isCopy, let refresh = auth.refreshToken, !refresh.isEmpty else { return untouched }
        let home = account.home
        let lineage = LoginLineage(environment: environment)
        let head = LoginCopies.fingerprint(refresh)
        // A login not known to be no copy is never observed: its head would go
        // into a lineage that may be another folder's.
        guard !account.isCopyUnconfirmed, let identity = account.loginIdentity,
              let line = lineage.observe(home: home, identity: identity, head: head) else {
            let margin = LoginSyncPlan.blindMargin(identity: account.loginIdentity, head: head, among: others, wasShared: lineage.wasShared(home: home))
            return Prepared(auth: auth, standing: nil, margin: margin)
        }
        let ring = LoginKeyRing(environment: environment)
        var keyKept = Self.keep(ring, home: home, identity: identity, head: line.head, token: refresh, environment: environment)
        var auth = auth
        var survey = LoginSyncPlan.survey(of: line, among: others)
        let mark = consents[identity]
        if mayWrite, mark != nil, let taken = take(survey, into: home, replacing: refresh, line: line, environment: environment) {
            auth = taken
            if let newRefresh = taken.refreshToken, !newRefresh.isEmpty,
               let moved = LoginLineage(environment: environment).observe(home: home, identity: identity, head: LoginCopies.fingerprint(newRefresh)) {
                keyKept = Self.keep(ring, home: home, identity: identity, head: moved.head, token: newRefresh, environment: environment)
                survey = LoginSyncPlan.survey(of: moved, among: others)
            }
        }
        let keepKey: @Sendable (String) -> Bool = { token in
            Self.keep(ring, home: home, identity: identity, head: LoginCopies.fingerprint(token), token: token, environment: environment)
        }
        // Behind, split or rewound, the token here is spent however old the
        // read: a Mac's lineage only grows.
        let standing = survey.standing
        switch standing {
        case .behind, .split, .rewound: return Prepared(auth: auth, standing: standing, margin: nil, keepKey: keepKey)
        case .alone, .shared: break
        }
        let wasShared = lineage.wasShared(home: home)
        guard fresh, let macID else {
            return Prepared(auth: auth, standing: standing, margin: LoginSyncPlan.unsureMargin(survey, macID: macID, wasShared: wasShared), keepKey: keepKey)
        }
        let now = environment.clock.now()
        let expiresIn = CodexTokenRefresh.expiry(of: auth.accessToken).map { $0.timeIntervalSince(now) }
        let early = LoginSyncPlan.Early(consent: LoginSyncPlan.Consent(mark, unread: consentUnread), keyKept: keyKept, settled: settled, unread: unread,
                                        wasShared: wasShared, now: now)
        return Prepared(auth: auth, standing: standing, margin: LoginSyncPlan.refreshMargin(survey, macID: macID, early: early, expiresIn: expiresIn), keepKey: keepKey)
    }

    private static func keep(_ ring: LoginKeyRing, home: String, identity: String, head: String, token: String, environment: Environment) -> Bool {
        do {
            try ring.keep(home: home, identity: identity, head: head, key: LoginTokenKey(refreshToken: token, identity: identity))
            return true
        } catch {
            environment.log.log("login sync: could not keep the key of \(home)'s login (\(error))")
            return false
        }
    }

    /// Where the login stands once the refresh is done, from the token it left.
    func standing(of account: AccountSnapshot, after auth: CodexAuth, environment: Environment) -> LoginSyncStanding? {
        guard !account.isCopy, !account.isCopyUnconfirmed,
              let refresh = auth.refreshToken, !refresh.isEmpty, let identity = account.loginIdentity,
              let line = LoginLineage(environment: environment).observe(home: account.home, identity: identity, head: LoginCopies.fingerprint(refresh)) else { return nil }
        return LoginSyncPlan.standing(of: line, among: others).standing
    }

    /// The login a Mac ahead sealed for the token here, written over `spent`;
    /// nil when none did (yet), it does not open, leads to a fingerprint this
    /// home held before (a rewound copy is never taken; a Mac ahead only by a
    /// login this rewound home moved past is no Mac ahead), is of another
    /// account, or could not be written. A login Codex wrote meanwhile is kept and returned.
    private func take(_ survey: LoginSyncPlan.Survey, into home: String, replacing spent: String, line: LoginLineage.Line, environment: Environment) -> CodexAuth? {
        guard !survey.ahead.isEmpty else { return nil }
        let key = LoginTokenKey(refreshToken: spent, identity: line.identity)
        var found: (login: SealedLogin, name: String)?
        for (record, entry) in survey.ahead where !line.lineage.contains(entry.head) {
            guard let sealed = entry.sealed.first(where: { $0.from == line.head }),
                  let login = LoginSeal.open(sealed.login, key: key, macID: record.macID, identity: entry.identity, to: entry.head, from: line.head) else { continue }
            found = (login, record.macName)
            break
        }
        guard let (login, name) = found else {
            environment.log.log("login sync: \(home) is behind, and no Mac ahead has sealed its login for this one yet")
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
