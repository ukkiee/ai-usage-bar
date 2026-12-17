import Foundation

/// The one public entry point of UsageCore. Each `refresh()` runs these steps in a
/// fixed order and returns a Snapshot:
///
///   1. accounts      (discovery, order, names, badges)
///   2. credentials   (Codex refresh, Delegated Refresh)
///   3. limits        (Claude and Codex, then one more read of a refused Claude
///                     login; Hidden Accounts are skipped), then Claude's Reset
///                     Credits for an Account not asked for them within
///                     `ResetClaimRules.grantInterval`
///                     (after the profile of a login renewed since)
///   4. token ledger, then Mac Totals in the background when it is on
///   5. price table
///   6. settings changed meanwhile; an Account shown again meanwhile gets one
///      more round of all six steps
///
/// Each step's work lives in its own file; this type only orders the steps and
/// owns what they share. One job runs at a time: the restore at launch, a
/// refresh, or a new discovery. A refresh asked for while another refresh runs
/// returns at once; one asked for during any other job runs when that job
/// ends. Showing a Hidden Account again runs a refresh, after the running job
/// when there is one. Every change to the snapshot goes to `changes`.
public actor UsageEngine {
    let environment: Environment
    /// False in a run that holds no lock on the state folder: no other process
    /// is kept from renewing the same login, so this one renews none. Each
    /// Account is read on the token it has; an expired one shows as an expired login.
    private let renewsLogins: Bool
    private var accounts: [AccountSnapshot] = []
    /// What the latest discovery found and the login each holds, so a change
    /// in the settings can be applied (and a shown Account read) without one.
    private var found: [FoundAccount] = []
    /// Each Account's login as last found on disk or renewed by a read since,
    /// so a later read never sends a refresh token that was already used.
    private var logins: [String: AccountLogin] = [:]
    /// Accounts shown again and not read since. Each is read by a refresh
    /// round whose discovery started after it was shown, never on a login
    /// found while it was hidden: the CLI may have written another one since.
    private var shownAgain: Set<String> = []
    /// Accounts with a request out for them; showing one of them again does
    /// not queue a second read.
    private var beingRead: Set<String> = []
    private var job: Job?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var hasDiscovered = false
    private var stored: [String: UsageReading]?
    /// The last read of `readings.json` came back empty, which is also how a
    /// file that could not be read comes back; it is read again each round
    /// until it gives readings.
    private var storedCameBackEmpty = false
    private var lastRefreshAt: Date?
    private let ledgerReader = TokenLedgerReader()
    private var tokenLedger: TokenLedger?
    private var firstLedgerRead: Task<Void, Never>?
    private let macTotalsKeeper = MacTotalsKeeper()
    /// nil while the user has Mac Totals off.
    private var macTotals: MacTotalsState?
    /// The setting as the engine last loaded the settings, in a discovery or
    /// when they changed. Kept rather than loaded again: a load can set a
    /// broken file aside, which must happen inside a job, not whenever the
    /// first read of the logs ends.
    private var macTotalsOn = false
    private var macTotalsPass: Task<Void, Never>?
    /// Something changed while a pass ran: one more pass follows it.
    private var macTotalsAgain = false
    /// The pass that follows `MacTotalsKeeper.syncRecheck` seconds after one
    /// that found an Other Mac's file on its way.
    private var macTotalsRecheck: Task<Void, Never>?
    /// Deletions of this Mac's Mac Ledger not yet awaited by `waitForMacTotals`.
    private var macTotalsTurnOffs: [Task<Void, Never>] = []
    private let loginSyncKeeper = LoginSyncKeeper()
    /// Login Sync as of its last pass; nil while Mac Totals is off (ADR 0006).
    private var loginSync: LoginSyncState?
    /// Mac Totals on with no pass to run (`loginSyncWorks` false), and a key
    /// file left there: published in place of `loginSync` so settings can offer
    /// "Use This Key" and "Remove Key" (ADR 0010). Told the way a pass tells
    /// it (`LoginSyncKeyUse`), without reading the key file.
    private var keyLeftWithoutPass = false
    /// Login Sync at work (Mac Totals on), as the settings last read say.
    private var loginSyncOn = false
    /// A key put in too (`AppSettings.codexLoginSync`): this Mac may seal and take logins with its key.
    private var loginSyncShares = false
    /// Login Sync has something to do here: Mac Totals on, with a Codex login
    /// to write about or a key put in. A Mac with no Codex login and
    /// no key in use writes no file and reads none, as before Login Sync.
    private var loginSyncWorks: Bool {
        loginSyncOn && (loginSyncShares || accounts.contains { $0.provider == .codex })
    }
    /// Homes whose login comes from another Mac, as the settings last read say;
    /// none while no key is put in.
    private var receivesLogin: Set<String> = []
    private var loginSyncPass: Task<Void, Never>?
    private var loginSyncAgain = false
    private var loginSyncTurnOffs: [Task<Void, Never>] = []
    /// When the rounds last started running without a gap (`LoginSyncPlan.gap`):
    /// a launch, or a wake from sleep.
    private var roundsSince: Date?
    private var lastRoundAt: Date?
    private let priceKeeper: PriceTableKeeper?
    private var priceTable: PriceTable?
    private var priceTableStatus = PriceTableStatus()
    /// The installed Claude Code's version, read once per run when it is first
    /// needed. A read that found none is not tried again in the run.
    private var claudeVersion: String?
    private var claudeVersionRead = false
    /// When each Claude Account's grants were last asked for (uptime): only a
    /// read that went out counts.
    private var grantsAskedAt: [String: TimeInterval] = [:]
    /// When each Codex Account's credit list was last read whole (uptime).
    private var creditListReadAt: [String: TimeInterval] = [:]
    /// When each Codex Account's credit list was last asked for (uptime),
    /// whether the answer came or not: only a read that went out counts.
    private var creditListAskedAt: [String: TimeInterval] = [:]
    /// Each Claude Account's organization, which a claim is addressed to.
    /// Kept for the run only, never on disk, and only for the login it was read with.
    private var organizations: [String: String] = [:]
    /// The login each Account's Reset Credits were last read for
    /// (`creditLogin`). When it changes, everything learned for the old one goes.
    private var creditLogins: [String: String] = [:]
    /// The latest Reset Credit read started for each Account (list or grants);
    /// the answer of an older one is dropped.
    private var creditReads: [String: Int] = [:]
    /// Accounts with a claim out or waiting to go; one at a time per Account.
    private var claiming: Set<String> = []
    /// Claims of this run with no known result, by login owner
    /// (`unconfirmedKey`): apart from the Accounts, so a login file that cannot
    /// be read for a while, or an Account off the list for a while, loses
    /// none, and shown on every Account whose login that owner is known to own.
    private var unconfirmed: [String: Unconfirmed] = [:]
    /// Claude Accounts whose refresh token changed after their organization
    /// was read, with that organization. A token renewed in place is likely
    /// the same organization, so the rows, count, grant read time and any
    /// unconfirmed claim are kept, but none is shown and no claim goes out
    /// until the profile is read again: the same organization keeps them all,
    /// another one starts over.
    private var unverified: [String: String] = [:]
    /// How many claims that went out have had their follow-up reads end, and
    /// for each owner (`unconfirmedKey`) the count when its last one did: a
    /// "Use" pressed before that sends nothing.
    private var claimsFollowedUp = 0
    private var ownerFollowedUp: [String: Int] = [:]
    /// Each line's latest claim result, by a serial that only grows, so the
    /// end of "Reset done" never takes down a result that came after it.
    private var resultsShown = 0
    private var resultSerials: [String: Int] = [:]

    private struct Unconfirmed {
        let item: ResetCreditItem
        let requestID: String
    }

    /// Every snapshot the engine moves to, in order: a job starting and
    /// ending, settings applied, the first read of the logs ending. Meant for
    /// one reader (`RefreshScheduler` passes it on to the app).
    public nonisolated let changes: AsyncStream<Snapshot>
    private let changesInput: AsyncStream<Snapshot>.Continuation

    private enum Job { case refresh, restore, other }

    /// Without `priceTable` the price step does nothing: no table, no download.
    public init(environment: Environment, priceTable: PriceTableSource? = nil, renewsLogins: Bool = true) {
        self.environment = environment
        self.renewsLogins = renewsLogins
        priceKeeper = priceTable.map(PriceTableKeeper.init(source:))
        (changes, changesInput) = AsyncStream.makeStream(of: Snapshot.self)
    }

    /// The accounts and their stored readings, before any refresh. It is a job
    /// like the others: a discovery that ended after a refresh would put back
    /// logins that refresh already renewed, and send a spent refresh token.
    public func restore() async -> Snapshot {
        while job != nil { await waitUntilIdle() }
        begin(.restore)
        loadStoredReadingsIfNeeded()
        ResetClaims(environment: environment).dropOld()
        _ = await discoverAccounts()
        publish()
        await readShownAgain()
        end()
        return snapshot
    }

    public var snapshot: Snapshot {
        Snapshot(accounts: accounts.map(shown), isRefreshing: job != nil, lastRefreshAt: lastRefreshAt, tokenLedger: tokenLedger, isReadingTokenLedger: firstLedgerRead != nil, priceTable: priceTable, priceTableStatus: priceTableStatus, isFindingAccounts: !hasDiscovered, macTotals: macTotals,
                 loginSync: loginSync ?? (keyLeftWithoutPass ? LoginSyncState(status: .checking, key: .unused) : nil))
    }

    @discardableResult
    public func refresh() async -> Snapshot {
        while let job {
            if job == .refresh { return snapshot }
            await waitUntilIdle()
        }
        begin(.refresh)
        await refreshRounds()
        end()
        return snapshot
    }

    /// The refresh itself, run by whoever holds the job: rounds of steps 1 to 6
    /// until no Account shown again is left unread.
    private func refreshRounds() async {
        if job != .refresh { begin(.refresh) }
        repeat {
            loadStoredReadingsIfNeeded()
            // Taken before discovery reads any login: an Account hidden now
            // and shown while this round runs may hold a login the CLI wrote
            // after discovery read its folder, so the next round reads it.
            let hiddenAtStart = hiddenInSettings()

            noteRoundStart()
            // 1. accounts
            _ = await discoverAccounts()
            shownAgain = Set(accounts.filter { !$0.isHidden && hiddenAtStart.contains($0.id) }.map(\.id))
            publish()
            await readLoginSyncIfStale()
            // 2. credentials and 3. limits
            await read(Set(accounts.map(\.id)).subtracting(shownAgain))
            await readDueResetGrants()
            await readDueCreditLists()
            // 4. token ledger, by the logins the limit reads used: renewed, or
            // read again after a CLI wrote a new one meanwhile, so the round's
            // limits and tokens belong to the same login.
            await updateTokenLedger(logins)
            updateMacTotals()
            updateLoginSync()
            // 5. price table
            await updatePriceTable()
            // 6. settings changed while this round ran: names, badges and
            // order are taken as they are now; an Account shown again meanwhile
            // is left for the next round.
            applySettings()
            lastRefreshAt = environment.clock.now()
        } while !shownAgain.isEmpty
    }

    private func hiddenInSettings() -> Set<String> {
        Set(SettingsStore(environment: environment).load().accounts.filter(\.value.isHidden).keys)
    }

    /// Applies the settings file to the Accounts (name, badge, order, hidden)
    /// after the settings screen changed it. No request goes out, except when
    /// an Account is shown again: then a refresh runs at once, the same one as
    /// the panel's button, or as the running job ends. During the restore at
    /// launch it waits for the restore: there are no Accounts to apply the
    /// settings to before it.
    public func settingsChanged() async -> Snapshot {
        while job == .restore { await waitUntilIdle() }
        applySettings()
        // Turned on or off, or a name or hiding that the Mac Ledger carries changed.
        updateMacTotals()
        updateLoginSync()
        guard job == nil, !shownAgain.isEmpty else {
            publish()
            return snapshot
        }
        await refreshRounds()
        end()
        return snapshot
    }

    /// Finds the Accounts again and reads `id` at once (steps 1 to 3 for it
    /// alone): after a CLI login made a new Account or renewed one ("Sign In Again"),
    /// or a folder was added or taken off the list by hand. A running job is
    /// waited for first, so its write-back cannot undo this read.
    public func rediscover(reading id: String? = nil) async -> Snapshot {
        while job != nil { await waitUntilIdle() }
        begin(.other)
        _ = await discoverAccounts()
        publish()
        if let id = id.flatMap(listedID), !shownAgain.contains(id) { await read([id]) }
        await readShownAgain()
        end()
        return snapshot
    }

    /// Finds the Accounts again after `id` was removed and takes its share out
    /// of the token ledger at once, so the ledger is the
    /// one read afresh with the Accounts left. A first read of the logs still
    /// running was given the Accounts from before the removal, so the share
    /// comes out once it ends. That wait holds no job: the first read can take
    /// a minute, and a new Account found after its login must not wait for it.
    public func accountRemoved(_ id: String) async -> Snapshot {
        while job != nil { await waitUntilIdle() }
        begin(.other)
        _ = await discoverAccounts()
        publish()
        if let firstLedgerRead {
            await readShownAgain()
            end()
            await firstLedgerRead.value
            while job != nil { await waitUntilIdle() }
            begin(.other)
        }
        await ledgerReader.forget(id)
        if tokenLedger != nil { await updateTokenLedger(logins) }
        updateMacTotals()
        updateLoginSync()
        await readShownAgain()
        end()
        return snapshot
    }

    /// The id discovery listed the folder `path` under: `path` itself, or
    /// the one name it kept for the same real folder.
    private func listedID(_ path: String) -> String? {
        if accounts.contains(where: { $0.id == path }) { return path }
        let real = environment.files.resolvingSymlinks(inPath: path)
        return accounts.first { environment.files.resolvingSymlinks(inPath: $0.home) == real }?.id
    }

    private func begin(_ job: Job) {
        self.job = job
        publish()
    }

    private func end() {
        job = nil
        publish()
        let waiting = idleWaiters
        idleWaiters = []
        waiting.forEach { $0.resume() }
    }

    private func waitUntilIdle() async {
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func publish() {
        changesInput.yield(snapshot)
    }

    /// As every job other than a refresh ends: an Account shown again during
    /// it is read by a refresh run before the job is let go.
    private func readShownAgain() async {
        guard !shownAgain.isEmpty else { return }
        await refreshRounds()
    }

    private func applySettings() {
        let settings = SettingsStore(environment: environment).load()
        macTotalsOn = settings.macTotals
        noteLoginSyncSettings(settings)
        // An Account taken off since its discovery is gone, not shown again.
        let discovery = AccountDiscovery(environment: environment)
        found = found.filter { discovery.isListed($0, in: settings) }
        let current = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        setAccounts(AccountOrder.arrange(found, saved: settings.order).accounts.compactMap { found in
            guard var account = current[found.home] else { return nil }
            let identity = AccountIdentity.snapshot(for: found, settings: settings.accounts[found.home])
            account.name = identity.name
            account.badge = identity.badge
            account.isHidden = identity.isHidden
            return account
        })
    }

    /// Every change to the list of Accounts goes through here, whether the
    /// settings or a discovery brought it, so an Account that was hidden and is
    /// not any more is always queued to be read (unless its read is already out).
    private func setAccounts(_ next: [AccountSnapshot]) {
        let wasHidden = Set(accounts.filter(\.isHidden).map(\.id))
        accounts = next
        // One gone is never read, so it would keep the refresh going round.
        shownAgain.formIntersection(next.map(\.id))
        shownAgain.formUnion(Set(next.filter { !$0.isHidden && wasHidden.contains($0.id) }.map(\.id)).subtracting(beingRead))
    }

    // MARK: 2. and 3. one Account's credentials and limits

    /// Steps 2 and 3 for these Accounts. Each runs on its own, so one slow
    /// answer (up to its 15 s limit) or a Delegated Refresh (up to 40 s) does
    /// not hold up the others. What each learned is written back by Account id
    /// onto the Accounts as they are now, so a change made in the settings
    /// meanwhile stays.
    private func read(_ ids: Set<String>) async {
        let chosen = accounts.filter { ids.contains($0.id) }
        let logins = logins
        let sync = loginSyncRound()
        let results = await withTaskGroup(of: AccountRead.self) { group in
            for account in chosen {
                guard let login = logins[account.id] else { continue }
                group.addTask { await self.read(account.id, login: login, sync: sync) }
            }
            var results: [AccountRead] = []
            for await result in group { results.append(result) }
            return results
        }
        for result in results {
            self.logins[result.id] = result.login
        }
        // Before the answers go on: a changed login drops what was learned for
        // the old one, never what this read learned for the new one.
        noteCreditLogins()
        for result in results {
            guard let fresh = result.account, let index = accounts.firstIndex(where: { $0.id == result.id }) else { continue }
            accounts[index].reading = fresh.reading
            accounts[index].problem = fresh.problem
            accounts[index].email = fresh.email
            // Claude's count comes from its grant read, never a limit read.
            if fresh.provider == .codex {
                accounts[index].resetCredits = fresh.resetCredits
                accounts[index].loginSync = result.loginSync
                accounts[index].accessExpiresAt = result.accessExpiresAt
            }
        }
        beingRead.subtract(ids)
        saveReadings()
    }

    private struct AccountRead: Sendable {
        let id: String
        /// The login as the last request used it: renewed where it was.
        let login: AccountLogin
        /// The Account as its limit read left it; nil when it was not read.
        let account: AccountSnapshot?
        /// Where a Codex login stands with the other Macs once renewed or taken.
        var loginSync: LoginSyncStanding? = nil
        /// When that login's access token expires.
        var accessExpiresAt: Date? = nil
    }

    /// Asked right before every request for an Account (token refresh,
    /// Delegated Refresh, limit read), with nothing awaited between it and the
    /// request: the Account as it is now when it may be asked for, or nil when
    /// it is hidden (or gone) by now. A request that passed it before the
    /// Account was hidden counts as already sent.
    private func mayAsk(_ id: String) -> AccountSnapshot? {
        guard let account = accounts.first(where: { $0.id == id }), !account.isHidden else {
            beingRead.remove(id)
            return nil
        }
        shownAgain.remove(id)
        beingRead.insert(id)
        return account
    }

    /// Credentials, limits, then a Claude login the usage endpoint refused (401)
    /// before its expiry gets a Delegated Refresh too, and one more read when
    /// that brings a new token. An expired-login problem on a login that had
    /// not expired can only be a 401.
    private nonisolated func read(_ id: String, login: AccountLogin, sync: LoginSyncRound?) async -> AccountRead {
        let environment = environment
        var login = login
        // The token refresh and Delegated Refresh do their own file work first
        // and ask this last, right before they send or start anything.
        let mayAskNow: @Sendable () async -> Bool = { await self.mayAsk(id) != nil }
        // 2. credentials
        guard let account = await mayAsk(id) else { return AccountRead(id: id, login: login, account: nil) }
        var standing: LoginSyncStanding?
        var accessExpiresAt: Date?
        switch login {
        case .codex(var auth):
            var refresh = CodexTokenRefresh(environment: environment)
            if let sync {
                let prepared = sync.prepare(account, auth: auth, mayWrite: renewsLogins, environment: environment)
                auth = prepared.auth
                refresh.refreshMargin = prepared.margin
                standing = prepared.standing
            }
            let resolved = await renew { await refresh.resolve(account, auth: auth, mayAsk: mayAskNow) } ?? auth
            if let sync, resolved.refreshToken != auth.refreshToken {
                standing = sync.standing(of: account, after: resolved, environment: environment)
            }
            login = .codex(resolved)
            accessExpiresAt = CodexTokenRefresh.expiry(of: resolved.accessToken)
        case .claude(.found(let oauth)) where !oauth.isValid(at: environment.clock.now()) && !account.isCopy:
            if let renewed = await renew({ await DelegatedRefresh(environment: environment).run(account, replacing: oauth, mayAsk: mayAskNow) }) {
                login = .claude(.found(renewed))
            }
        case .claude:
            break
        }
        // 3. limits
        guard let shown = await mayAsk(id) else { return AccountRead(id: id, login: login, account: nil) }
        var read: AccountSnapshot
        switch login {
        case .claude(let lookup):
            read = await ClaudeLimitReader(environment: environment).read(shown, credential: lookup)
        case .codex(let auth):
            read = await CodexUsageReader(environment: environment).read(shown, auth: auth)
        }
        if read.provider == .claude, read.problem == .loginExpired, !read.isCopy,
           case .claude(.found(let oauth)) = login, oauth.isValid(at: environment.clock.now()),
           let refused = await mayAsk(id),
           let renewed = await renew({ await DelegatedRefresh(environment: environment).run(refused, replacing: oauth, mayAsk: mayAskNow) }) {
            login = .claude(.found(renewed))
            if let shown = await mayAsk(id) {
                read = await ClaudeLimitReader(environment: environment).read(shown, credential: .found(renewed))
            }
        }
        return AccountRead(id: id, login: login, account: read, loginSync: standing, accessExpiresAt: accessExpiresAt)
    }

    /// Every login renewal of a round goes through here: the Codex token
    /// refresh and each Delegated Refresh. nil, with nothing done, in a run
    /// that may not renew logins.
    private nonisolated func renew<T>(_ attempt: () async -> T?) async -> T? {
        guard renewsLogins else { return nil }
        return await attempt()
    }

    // MARK: 1. accounts

    /// Updates `accounts` to what is on disk now and hands back each Account's
    /// login, keyed by Account id.
    private func discoverAccounts() async -> [String: AccountLogin] {
        let discovery = AccountDiscovery(environment: environment)
        let discovered = await discovery.discover()
        // Saving the order once an Account is first seen is what puts a later
        // newcomer at the end of its group rather than among the others by name.
        // Only those the settings still list, as they are under the lock: an
        // Account removed while discovery read the folders gets no place back.
        var found = AccountOrder.arrange(discovered, saved: []).accounts
        let settings: AppSettings
        do {
            settings = try SettingsStore(environment: environment).update { saved in
                let arranged = AccountOrder.arrange(discovered.filter { discovery.isListed($0, in: saved) }, saved: saved.order)
                found = arranged.accounts
                saved.order = arranged.order
            }
        } catch {
            environment.log.log("settings: could not save the account order: \(error)")
            settings = SettingsStore(environment: environment).load()
            found = AccountOrder.arrange(discovered.filter { discovery.isListed($0, in: settings) }, saved: settings.order).accounts
        }
        self.found = found
        macTotalsOn = settings.macTotals
        noteLoginSyncSettings(settings)
        hasDiscovered = true
        let logins = Dictionary(found.map { ($0.home, $0.login) }, uniquingKeysWith: { first, _ in first })
        self.logins = logins
        let copies = LoginCopies(environment: environment).ids(in: logins, onDisk: AccountDiscovery(environment: environment).scanLoginFiles())
        setAccounts(merge(found.map { found in
            var account = AccountIdentity.snapshot(for: found, settings: settings.accounts[found.home])
            account.isCopy = copies.copies.contains(found.home)
            account.isCopyUnconfirmed = copies.unconfirmed.contains(found.home)
            switch found.provider {
            case .claude: (account.email, account.loginIdentity) = ClaudeOAuthAccount.read(found, environment: environment)
            case .codex: account.loginIdentity = LoginIdentity.codex(home: found.home, files: environment.files)
            }
            return account
        }))
        noteCreditLogins()
        return logins
    }

    /// Takes who each Account is (name, badge, order, hidden) from this discovery
    /// and keeps what was learned by reading it (reading, problem); a newly found
    /// one starts from its stored reading.
    private func merge(_ discovered: [AccountSnapshot]) -> [AccountSnapshot] {
        discovered.map { found in
            var fresh = found
            if let known = accounts.first(where: { $0.id == found.id }) {
                fresh.reading = known.reading ?? storedReading(of: found)
                fresh.problem = known.problem
                fresh.email = fresh.email ?? known.email
                fresh.loginIdentity = fresh.loginIdentity ?? known.loginIdentity
                fresh.resetCredits = known.resetCredits
                fresh.resetCreditList = known.resetCreditList
                fresh.loginSync = known.loginSync
                fresh.accessExpiresAt = known.accessExpiresAt
            } else {
                fresh.reading = storedReading(of: found)
            }
            return fresh
        }
    }

    /// A reading stored under this id by another Provider is not this
    /// Account's (the folder was replaced); it is left for a fresh one.
    private func storedReading(of account: AccountSnapshot) -> UsageReading? {
        guard let kept = stored?[account.id], kept.provider == account.provider else { return nil }
        return kept
    }

    // MARK: Reset Credits

    /// Asked right before every Reset Credit request, with nothing awaited
    /// between it and the request: false when the Account is hidden (or gone)
    /// by now, or shown again and not read since (its login may be stale).
    private func mayAskCredits(_ id: String) -> Bool {
        accounts.contains { $0.id == id && !$0.isHidden } && !shownAgain.contains(id)
    }

    private func updateCredits(_ id: String, _ change: (inout AccountSnapshot) -> Void) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        change(&accounts[index])
    }

    /// What tells one login of an Account from the next for its Reset
    /// Credits: Codex's account id, Claude's refresh token. A Claude token
    /// renewed in place may be the same organization: its profile is read
    /// again before anything of it is shown or claimed (`unverified`).
    private static func creditLogin(_ login: AccountLogin?) -> String? {
        switch login {
        case .codex(let auth)?:
            if let account = auth.accountID, !account.isEmpty { return "account " + account }
            return "token " + (auth.refreshToken ?? auth.accessToken)
        case .claude(.found(let oauth))?:
            return "token " + (oauth.refreshToken ?? oauth.accessToken)
        default:
            return nil
        }
    }

    /// Run whenever `logins` changes. An Account found with another login than
    /// the one its Reset Credits were read for loses everything learned for
    /// the old one (`forgetCredits`), and any read still out for the old login
    /// is dropped when it answers. A Claude login whose organization was read
    /// is only unverified (`unverified`) until its profile is read again; one
    /// whose organization was never read keeps everything. A login that is
    /// gone for a while (a Keychain that cannot be read) changes nothing.
    private func noteCreditLogins() {
        for (id, login) in logins {
            guard let key = Self.creditLogin(login) else { continue }
            if let known = creditLogins[id], known != key {
                if case .claude = login {
                    // With no organization read, a renewed token is the same
                    // login: nothing is read again for it (one grant read per `ResetClaimRules.grantInterval`).
                    if let organization = organizations[id] ?? unverified[id] {
                        organizations[id] = nil
                        unverified[id] = organization
                    }
                } else {
                    forgetCredits(id)
                }
            }
            creditLogins[id] = key
        }
    }

    /// The rows, count (whichever Provider), list and grant read times and
    /// organization of the Account's login. A claim of it that is out keeps
    /// its "Resetting…".
    private func forgetCredits(_ id: String) {
        organizations[id] = nil
        unverified[id] = nil
        grantsAskedAt[id] = nil
        creditListReadAt[id] = nil
        creditListAskedAt[id] = nil
        creditReads[id, default: 0] += 1
        updateCredits(id) { account in
            let claiming = account.resetCreditList.claimingID
            account.resetCredits = nil
            account.resetCreditList = ResetCreditList()
            account.resetCreditList.claimingID = claiming
        }
    }

    /// Who owns the Account's login now, as a fingerprint: Codex's account,
    /// Claude's organization once read for this login. nil while unknown.
    private func owner(of id: String) -> String? {
        guard unverified[id] == nil else { return nil }
        switch logins[id] {
        case .codex(let auth)?:
            guard let account = auth.accountID, !account.isEmpty else { return nil }
            return LoginCopies.fingerprint(account)
        case .claude?:
            return organizations[id].map(LoginCopies.fingerprint)
        default:
            return nil
        }
    }

    private static func unconfirmedKey(_ service: Provider, owner: String) -> String {
        service.rawValue + " " + owner
    }

    /// The Account as the panel sees it: its unconfirmed claim is the one its
    /// login's owner has, and an unverified Claude login shows no rows or count.
    private func shown(_ account: AccountSnapshot) -> AccountSnapshot {
        var account = account
        let owner = owner(of: account.id)
        let kept = owner.flatMap { unconfirmed[Self.unconfirmedKey(account.provider, owner: $0)] }
        account.resetCreditList.owner = owner
        account.resetCreditList.login = Self.creditLogin(logins[account.id]).map(LoginCopies.fingerprint)
        account.resetCreditList.unconfirmed = kept?.item
        account.resetCreditList.unconfirmedRequestID = kept?.requestID
        if unverified[account.id] != nil {
            account.resetCreditList.items = nil
            account.resetCredits = nil
        }
        return account
    }

    /// The installed Claude Code's version, read once per run.
    private func installedClaudeVersion() async -> String? {
        if !claudeVersionRead {
            claudeVersion = await ClaudeVersion(environment: environment).read()
            claudeVersionRead = true
        }
        return claudeVersion
    }

    /// The organization of the Account's Claude login: the one read for this
    /// login, or its profile read now. An unverified login is settled here:
    /// the same organization keeps what was learned, another one forgets it.
    /// nil when the profile cannot be read or the Account is hidden by now.
    private func organization(of id: String, oauth: ClaudeOAuth, version: String) async -> String? {
        if let known = organizations[id] { return known }
        let login = Self.creditLogin(logins[id])
        guard mayAskCredits(id) else { return nil }
        guard let read = await ResetCreditReads.claudeOrganization(oauth: oauth, version: version, environment: environment),
              Self.creditLogin(logins[id]) == login else { return nil }
        if let before = unverified.removeValue(forKey: id), before != read { forgetCredits(id) }
        organizations[id] = read
        return read
    }

    /// Profiles of the Claude logins whose token changed since their
    /// organization was read, before any of their grants is read again.
    private func verifyOrganizations() async {
        let ids = accounts.filter { unverified[$0.id] != nil && !$0.isHidden && !shownAgain.contains($0.id) }.map(\.id)
        guard !ids.isEmpty, let version = await installedClaudeVersion() else { return }
        for id in ids {
            guard case .claude(.found(let oauth))? = logins[id], oauth.isValid(at: environment.clock.now()) else { continue }
            _ = await organization(of: id, oauth: oauth, version: version)
        }
    }

    /// Starts a Reset Credit read of `id`: what it hands back is passed to
    /// `isLatest` when the answer is in.
    private func startCreditRead(_ id: String) -> Int {
        creditReads[id, default: 0] += 1
        return creditReads[id]!
    }

    /// Whether a read started as `serial` for `login` is still the one to show:
    /// no read of the Account started after it and its login is the same.
    private func isLatest(_ id: String, serial: Int, login: String?) -> Bool {
        creditReads[id] == serial && Self.creditLogin(logins[id]) == login
    }

    /// `mayAskCredits` for a grant read, which counts toward the hourly limit
    /// only once it passes here and goes out.
    private func mayAskGrants(_ id: String) -> Bool {
        guard mayAskCredits(id) else { return false }
        grantsAskedAt[id] = environment.clock.uptime()
        return true
    }

    /// Claude's grants are rate-limited hard, so each Account is asked at most
    /// once per `ResetClaimRules.grantInterval`: at the first refresh of a run,
    /// then at the first refresh that long after the last ask, and right after
    /// a claim.
    private func readDueResetGrants() async {
        await verifyOrganizations()
        let now = environment.clock.uptime()
        let due = accounts.filter { account in
            account.provider == .claude && !account.isHidden && !shownAgain.contains(account.id)
                && grantsAskedAt[account.id].map { now - $0 >= ResetClaimRules.grantInterval } ?? true
        }
        await readResetGrants(Set(due.map(\.id)))
    }

    /// An Account whose login is not usable now or not verified yet
    /// (`unverified`), or that is hidden by the time its read would go out, is
    /// not asked, and is due again at the next refresh. With no `claude` to take a version from nothing is asked and no
    /// line shows. A read that fails keeps the count and rows the last one
    /// that worked found, except `afterClaim`: the claim just changed them.
    private func readResetGrants(_ ids: Set<String>, afterClaim: Bool = false) async {
        let now = environment.clock.now()
        let asks: [(id: String, oauth: ClaudeOAuth)] = accounts.compactMap { account in
            guard ids.contains(account.id), account.problem != .loginExpired, unverified[account.id] == nil,
                  case .claude(.found(let oauth))? = logins[account.id], oauth.isValid(at: now) else { return nil }
            return (account.id, oauth)
        }
        guard !asks.isEmpty, let version = await installedClaudeVersion() else { return }
        let reads = asks.map { (id: $0.id, oauth: $0.oauth, serial: startCreditRead($0.id), login: Self.creditLogin(.claude(.found($0.oauth)))) }
        let environment = environment
        let results = await withTaskGroup(of: (id: String, serial: Int, login: String?, asked: Bool, items: [ResetCreditItem]?).self) { group in
            for ask in reads {
                group.addTask {
                    guard await self.mayAskGrants(ask.id) else { return (ask.id, ask.serial, ask.login, false, nil) }
                    return (ask.id, ask.serial, ask.login, true, await ResetCreditReads.claudeGrants(oauth: ask.oauth, version: version, environment: environment))
                }
            }
            var results: [(id: String, serial: Int, login: String?, asked: Bool, items: [ResetCreditItem]?)] = []
            for await result in group { results.append(result) }
            return results
        }
        for result in results where result.asked && isLatest(result.id, serial: result.serial, login: result.login) {
            // The grants are refused now and then (429); clearing on that would
            // hide the line for the hour until the next ask.
            guard result.items != nil || afterClaim else { continue }
            updateCredits(result.id) { account in
                account.resetCredits = result.items?.resetCount
                account.resetCreditList.items = result.items
            }
        }
        publish()
    }

    /// Opening an Account's Reset Credit line. Codex's list is read unless one
    /// read within `ResetClaimRules.listKeptFor` is at hand and no read failed since; Claude's
    /// rows come with its grants, so nothing is asked for. A Hidden Account is
    /// never asked.
    public func loadResetCredits(_ id: String) async -> Snapshot {
        guard let account = accounts.first(where: { $0.id == id }), account.provider == .codex, !account.isHidden,
              !account.resetCreditList.isLoading, case .codex(let auth)? = logins[id] else { return snapshot }
        if let readAt = creditListReadAt[id], account.resetCreditList.items != nil, !account.resetCreditList.loadFailed,
           environment.clock.uptime() - readAt < ResetClaimRules.listKeptFor {
            return snapshot
        }
        await readCreditList(id, auth: auth)
        return snapshot
    }

    /// Codex's list is read with no line opened, so the chip knows what the
    /// count alone does not. An Account is due at the first refresh of a run,
    /// `ResetClaimRules.listReadInterval` after its last whole read, or while
    /// it has no list or its list disagrees with the usage answer's count; never
    /// sooner than `ResetClaimRules.listRetryInterval` after its last ask. Only an Account with one or
    /// more left and a Codex login is read. A read the line started that is
    /// still out keeps the refresh's read from going (`readCreditList`).
    private func readDueCreditLists() async {
        let now = environment.clock.uptime()
        let due: [(id: String, auth: CodexAuth)] = accounts.compactMap { account in
            guard account.provider == .codex, !account.isHidden, !shownAgain.contains(account.id),
                  account.problem != .loginExpired, let left = account.resetCredits, left > 0,
                  case .codex(let auth)? = logins[account.id] else { return nil }
            if let asked = creditListAskedAt[account.id], now - asked < ResetClaimRules.listRetryInterval { return nil }
            guard let items = account.resetCreditList.items, let readAt = creditListReadAt[account.id] else {
                return (account.id, auth)
            }
            guard items.resetCount != left || now - readAt >= ResetClaimRules.listReadInterval else { return nil }
            return (account.id, auth)
        }
        await withTaskGroup(of: Void.self) { group in
            for read in due {
                group.addTask { await self.readCreditList(read.id, auth: read.auth, quietly: true) }
            }
        }
    }

    /// A quiet read (`readDueCreditLists`) shows neither "Loading…" nor a
    /// failure. A read that fails leaves the list as it was; one the line
    /// started says it failed, and the popover shows that in place of the rows.
    private func readCreditList(_ id: String, auth: CodexAuth, quietly: Bool = false) async {
        // Checked as the read starts, not when it was chosen: the line may have
        // started a read in between, and a quiet read started after it would
        // take the rows from it, so the line's "Loading…" would never end.
        if quietly, accounts.first(where: { $0.id == id })?.resetCreditList.isLoading == true { return }
        let serial = startCreditRead(id)
        let login = Self.creditLogin(.codex(auth))
        if !quietly {
            updateCredits(id) { $0.resetCreditList.isLoading = true; $0.resetCreditList.loadFailed = false }
            publish()
        }
        var items: [ResetCreditItem]?
        if mayAskCredits(id) {
            creditListAskedAt[id] = environment.clock.uptime()
            items = await ResetCreditReads.codexList(auth: auth, environment: environment)
        }
        // A read started later, or for another login, owns the rows now.
        guard isLatest(id, serial: serial, login: login) else { return }
        if items != nil { creditListReadAt[id] = environment.clock.uptime() }
        if quietly {
            guard let items else { return }
            updateCredits(id) { account in
                account.resetCreditList.items = items
                account.resetCreditList.loadFailed = false
            }
        } else {
            updateCredits(id) { account in
                account.resetCreditList.isLoading = false
                if let items { account.resetCreditList.items = items }
                account.resetCreditList.loadFailed = items == nil
            }
        }
        publish()
    }

    /// The one way a claim is sent: one claim request per call, to `target`
    /// as the caller fixed it. Internal on purpose: the app only shows Reset
    /// Credits and has no way to claim one, so a call from outside the module
    /// does not build; tests reach it through `@testable import`.
    /// It runs as a job of its own, never inside a refresh, and nothing sends
    /// it again: a claim whose result is unknown goes again only through
    /// another call with the same request id. A second call for an Account
    /// whose claim is still out does nothing; whether it may go at all is
    /// `claim`'s to say. The result goes to `changes` as soon as it is known,
    /// before the reads that follow it.
    func claimResetCredit(_ target: ResetClaimTarget) async -> Snapshot {
        let id = target.account
        guard let account = accounts.first(where: { $0.id == id }), !account.isHidden, account.provider == target.service,
              !claiming.contains(id) else { return snapshot }
        let pressedAt = claimsFollowedUp
        claiming.insert(id)
        updateCredits(id) { $0.resetCreditList.claimingID = target.credit }
        showResult(nil, on: id)
        publish()
        while job != nil { await waitUntilIdle() }
        begin(.other)
        let sent = await claim(target, pressedAt: pressedAt)
        claiming.remove(id)
        settle(sent, target: target)
        await readAfter(sent, target: target)
        updateCredits(id) { $0.resetCreditList.isReadingAfterClaim = false }
        if sent.wasSent, let owner = sent.owner {
            claimsFollowedUp += 1
            ownerFollowedUp[owner] = claimsFollowedUp
        }
        // As every job ends: an Account shown again meanwhile is read now.
        await readShownAgain()
        end()
        return snapshot
    }

    /// The claim "Reset" sends from the row of \`credit\` the panel draws now:
    /// "Check Again" when it is the credit of the owner's unconfirmed claim.
    func claimResetCredit(account id: String, credit: String) async -> Snapshot {
        guard let account = accounts.first(where: { $0.id == id }) else { return snapshot }
        let list = shown(account).resetCreditList
        let requestID = list.unconfirmed?.id == credit ? list.unconfirmedRequestID : nil
        return await claimResetCredit(ResetClaimTarget(account: id, service: account.provider, owner: list.owner,
                                                       login: list.owner == nil ? list.login : nil, credit: credit, requestID: requestID))
    }

    /// What came of a claim, and what it was for.
    private struct Claimed {
        var outcome: ResetClaimOutcome
        /// \`unconfirmedKey\` of the owner it went out for.
        var owner: String?
        var requestID: String?
        var item: ResetCreditItem?
        /// The claim request went out and was answered or timed out.
        var wasSent = false
    }

    /// The login the folder holds on disk now, read again for a claim: the
    /// one it goes out on. The copy the latest discovery kept (\`logins\`) may
    /// be another login by now. It is only read: a Claude credential is never
    /// written (ADR 0001), and \`logins\` is left as it is, since a Codex login
    /// this run renewed may be newer than a file it could not write back.
    private func loginOnDisk(_ id: String, service: Provider) async -> AccountLogin? {
        switch service {
        case .codex:
            return CodexAuth.read(home: id, files: environment.files).map(AccountLogin.codex)
        case .claude:
            guard case .found(let oauth) = await ClaudeCredentialStore(environment: environment).lookup(home: id) else { return nil }
            return .claude(.found(oauth))
        }
    }

    /// Who owns \`login\` as a claim is addressed: Codex's account id, or the
    /// organization Claude's profile names for this very token. An
    /// organization already read for the same login is used again; a login
    /// the engine does not hold yet has its profile read now and kept nowhere.
    private func owner(ofLogin login: AccountLogin, account id: String, version: String?) async -> String? {
        switch login {
        case .codex(let auth):
            guard !auth.accessToken.isEmpty, let account = auth.accountID, !account.isEmpty else { return nil }
            return account
        case .claude(.found(let oauth)):
            guard let version, oauth.isValid(at: environment.clock.now()) else { return nil }
            if Self.creditLogin(login) == Self.creditLogin(logins[id]) {
                return await organization(of: id, oauth: oauth, version: version)
            }
            guard mayAskCredits(id) else { return nil }
            return await ResetCreditReads.claudeOrganization(oauth: oauth, version: version, environment: environment)
        case .claude:
            return nil
        }
    }

    /// The gate every claim passes, in this order: the claims file is read
    /// and written; the folder's login is read again from disk and its owner
    /// must be the one the dialog was opened for (else "Couldn't reset");
    /// a "Use" of an owner with a claim of this run still unconfirmed, or one
    /// still being followed up when this press came (\`pressedAt\`), sends
    /// nothing; only then is the credit itself checked and the request id
    /// taken. Right before the claim goes, the folder must still hold that
    /// login, and a new claim's Claude grant must not have ended by now.
    private func claim(_ target: ResetClaimTarget, pressedAt: Int) async -> Claimed {
        let id = target.account
        let service = target.service
        guard let account = accounts.first(where: { $0.id == id }), !account.isHidden else { return Claimed(outcome: .notSent) }
        let mayAsk: @Sendable () async -> Bool = { await self.mayAskCredits(id) }
        if service == .claude, !ClaudeResetGrants.isGrantID(target.credit) { return Claimed(outcome: .notSent) }
        // Every press reads and writes the claims file before anything else goes out.
        guard ResetClaims(environment: environment).prepare() else { return Claimed(outcome: .notSent) }
        let version = service == .claude ? await installedClaudeVersion() : nil
        if service == .claude, version == nil { return Claimed(outcome: .notSent) }

        // 1. Whose login the folder holds now.
        guard let held = await loginOnDisk(id, service: service),
              let owner = await owner(ofLogin: held, account: id, version: version) else {
            environment.log.log("\(id): the folder's login or its owner cannot be read now; nothing is sent")
            return Claimed(outcome: .notSent)
        }
        let fingerprint = LoginCopies.fingerprint(owner)
        // A claim confirmed before its owner was known is tied to the login itself.
        let confirmed = target.owner.map { $0 == fingerprint }
            ?? (target.login != nil && target.login == Self.creditLogin(held).map(LoginCopies.fingerprint))
        guard confirmed else {
            environment.log.log("\(id): the login is not the one the claim was confirmed for; nothing is sent")
            return Claimed(outcome: .notSent)
        }
        let key = Self.unconfirmedKey(service, owner: fingerprint)

        // 2. One claim at a time per owner, whichever folder or row asks.
        let kept = unconfirmed[key]
        let item: ResetCreditItem?
        if let recheck = target.requestID {
            item = kept?.requestID == recheck ? kept?.item : nil
        } else {
            guard kept == nil, ownerFollowedUp[key, default: .min] <= pressedAt else {
                environment.log.log("\(id): its owner has a claim being checked; nothing is sent")
                return Claimed(outcome: .pending)
            }
            // 3. The credit.
            switch service {
            case .codex:
                // Codex's rows are what its server lists as available.
                guard let listed = account.resetCreditList.items?.first(where: { $0.id == target.credit && $0.count >= 1 }) else {
                    return Claimed(outcome: .noLongerAvailable)
                }
                item = listed
            case .claude:
                if grantsAskedAt[id] == nil, unverified[id] == nil { await readResetGrants([id]) }
                if let refused = liveGrant(id, target.credit) { return refused }
                item = accounts.first(where: { $0.id == id })?.resetCreditList.items?.first { $0.id == target.credit }
            }
        }

        // 4. The request id, on disk before anything is sent.
        let claims = ResetCreditClaim(environment: environment)
        let requestID: String
        switch claims.take(owner: owner, service: service, credit: target.credit, recheck: target.requestID, home: id) {
        case .id(let taken): requestID = taken
        case .outcome(let outcome): return Claimed(outcome: outcome, owner: key, requestID: target.requestID, item: item)
        }

        // 5. As it goes: the same login, and a new claim's grant still live.
        guard let sending = await loginOnDisk(id, service: service), Self.creditLogin(sending) == Self.creditLogin(held) else {
            environment.log.log("\(id): the folder's login changed as the claim was about to go; nothing is sent")
            return Claimed(outcome: .notSent)
        }
        let sent: ResetCreditClaim.Sent
        switch sending {
        case .codex(let auth):
            sent = await claims.codex(home: id, auth: auth, creditID: target.credit, requestID: requestID, mayAsk: mayAsk)
        case .claude(.found(let oauth)):
            if target.requestID == nil, let refused = liveGrant(id, target.credit) { return refused }
            guard let version else { return Claimed(outcome: .notSent) }
            sent = await claims.claude(home: id, oauth: oauth, version: version, organization: owner, grantID: target.credit, requestID: requestID, mayAsk: mayAsk)
        case .claude:
            return Claimed(outcome: .notSent)
        }
        return Claimed(outcome: sent.outcome, owner: key, requestID: sent.requestID, item: item, wasSent: sent.wasSent)
    }

    /// nil when the Account's grant \`credit\` is there, has a reset left, has
    /// not ended by the clock now and may be used now; else what to say.
    private func liveGrant(_ id: String, _ credit: String) -> Claimed? {
        guard let items = accounts.first(where: { $0.id == id })?.resetCreditList.items else { return Claimed(outcome: .notSent) }
        let now = environment.clock.now()
        guard let found = items.first(where: { $0.id == credit && $0.count >= 1 && ($0.expiresAt.map { $0 > now } ?? true) }) else {
            return Claimed(outcome: .noLongerAvailable)
        }
        return found.isUsable ? nil : Claimed(outcome: .notNow)
    }

    /// Puts the result on the line and sends it to \`changes\` at once. A result
    /// known for an owner's unconfirmed claim goes on every line that offered
    /// "Check Again" for it, and takes the button off them all.
    private func settle(_ claimed: Claimed, target: ResetClaimTarget) {
        let id = target.account
        let at = environment.clock.now()
        var shownOn = [id]
        if let key = claimed.owner, let requestID = claimed.requestID {
            if claimed.outcome == .unknown, let item = claimed.item {
                unconfirmed[key] = Unconfirmed(item: item, requestID: requestID)
            } else if claimed.outcome.settles, unconfirmed[key]?.requestID == requestID {
                unconfirmed[key] = nil
                for other in accounts where other.id != id && owner(of: other.id).map({ Self.unconfirmedKey(other.provider, owner: $0) }) == key {
                    shownOn.append(other.id)
                }
            }
        }
        let shown = shownOn.map { (id: $0, serial: showResult(claimed.outcome, on: $0, at: at)) }
        updateCredits(id) { account in
            account.resetCreditList.claimingID = nil
            account.resetCreditList.isReadingAfterClaim = claimed.wasSent
            if claimed.wasSent, claimed.outcome == .claimed, account.provider == .codex {
                account.resetCreditList.items?.removeAll { $0.id == target.credit }
            }
            if claimed.wasSent, claimed.outcome == .loginExpired { account.problem = .loginExpired }
        }
        publish()
        if claimed.outcome == .claimed { takeDownClaimedText(shown) }
    }

    /// Sets a line's result and hands back the serial that tells it from any
    /// result set later.
    @discardableResult
    private func showResult(_ outcome: ResetClaimOutcome?, on id: String, at: Date? = nil) -> Int {
        resultsShown += 1
        resultSerials[id] = resultsShown
        updateCredits(id) { $0.resetCreditList.outcome = outcome; $0.resetCreditList.outcomeAt = outcome == nil ? nil : at }
        return resultsShown
    }

    /// "Reset done" shows for `PanelResetCredits.claimedShownFor` of the monotonic clock from when it
    /// was known, whatever the wall clock does. Then the result itself is
    /// taken off the lines it went on, so the snapshot sent is a new one the
    /// app draws again; a result that came since on a line is left alone.
    private func takeDownClaimedText(_ shown: [(id: String, serial: Int)]) {
        let clock = environment.clock
        Task { [weak self] in
            try? await clock.sleep(seconds: PanelResetCredits.claimedShownFor)
            await self?.takeDown(shown)
        }
    }

    private func takeDown(_ shown: [(id: String, serial: Int)]) {
        var changed = false
        for line in shown where resultSerials[line.id] == line.serial
            && accounts.first(where: { $0.id == line.id })?.resetCreditList.outcome == .claimed {
            showResult(nil, on: line.id)
            changed = true
        }
        if changed { publish() }
    }

    /// What a claim's answer calls for: a worked one reads the usage (and
    /// Claude's grants) again, a credit no longer there reads the rows again.
    private func readAfter(_ claimed: Claimed, target: ResetClaimTarget) async {
        guard claimed.wasSent else { return }
        let id = target.account
        switch (logins[id], claimed.outcome) {
        case (.codex?, .claimed):
            await read([id])
        case (.codex(let auth)?, .noLongerAvailable):
            await readCreditList(id, auth: auth)
        case (.claude?, .claimed):
            await read([id])
            await readResetGrants([id], afterClaim: true)
        case (.claude?, .noLongerAvailable):
            await readResetGrants([id], afterClaim: true)
        default:
            break
        }
    }

    // MARK: 4. token ledger

    /// The first read of the logs runs in the background, since it reads a month of
    /// them; until it ends the snapshot says so. It runs as user-initiated work
    /// because the usage chart waits for it, and on a busy Mac utility work can be
    /// held back behind everything else and kept on the efficiency cores. Later
    /// refreshes read only what was appended, which is quick enough to wait for,
    /// and run as utility work whoever asked for the refresh.
    private func updateTokenLedger(_ logins: [String: AccountLogin]) async {
        let sources = accounts.map { LedgerSource(account: $0, login: logins[$0.id]) }
        let reader = ledgerReader
        let environment = environment
        if tokenLedger != nil {
            // Awaited through a continuation, not the task's value: awaiting the
            // value would raise the read to the caller's priority.
            tokenLedger = await withCheckedContinuation { done in
                Task.detached(priority: .utility) {
                    done.resume(returning: await reader.update(sources, environment: environment))
                }
            }
        } else if firstLedgerRead == nil {
            firstLedgerRead = Task.detached(priority: .userInitiated) { [weak self] in
                let ledger = await reader.update(sources, environment: environment)
                await self?.finishFirstLedgerRead(ledger)
            }
        }
    }

    private func finishFirstLedgerRead(_ ledger: TokenLedger) {
        tokenLedger = ledger
        firstLedgerRead = nil
        publish()
        // The passes before this one had no ledger to write.
        updateMacTotals()
    }

    /// The snapshot once the first read of the logs has ended (at once when none runs).
    public func waitForTokenLedger() async -> Snapshot {
        if let firstLedgerRead { await firstLedgerRead.value }
        return snapshot
    }

    // MARK: 4. Mac Totals

    /// Starts a pass while the user has Mac Totals on, or deletes this Mac's
    /// Mac Ledger once it was turned off (ADR 0005). Never awaited: a pass can
    /// wait on macOS's permission prompt or on iCloud, and the limits and the
    /// menu bar must not. A pass asked for while one runs follows it, once.
    private func updateMacTotals() {
        guard macTotalsOn else {
            if macTotals != nil {
                macTotals = nil
                macTotalsAgain = false
                let keeper = macTotalsKeeper
                let environment = environment
                macTotalsTurnOffs.append(Task.detached(priority: .utility) { await keeper.turnOff(environment: environment) })
                publish()
            }
            return
        }
        if macTotals == nil {
            macTotals = MacTotalsState(status: .checking)
            publish()
        }
        guard macTotalsPass == nil else {
            macTotalsAgain = true
            return
        }
        let input = MacTotalsInput(ledger: tokenLedger, accounts: accounts)
        let keeper = macTotalsKeeper
        let environment = environment
        macTotalsPass = Task.detached(priority: .utility) { [weak self] in
            let state = await keeper.pass(input, environment: environment)
            await self?.finishMacTotalsPass(state)
        }
    }

    private func finishMacTotalsPass(_ state: MacTotalsState) {
        macTotalsPass = nil
        // Turned off while it ran: off it stays.
        guard macTotals != nil else { return }
        macTotals = state
        publish()
        if macTotalsAgain {
            macTotalsAgain = false
            updateMacTotals()
        } else {
            recheckWhileSyncing(state)
        }
    }

    private func recheckWhileSyncing(_ state: MacTotalsState) {
        let now = environment.clock.now()
        guard macTotalsRecheck == nil, state.others.contains(where: { $0.isSyncing(now: now) }) else { return }
        let clock = environment.clock
        macTotalsRecheck = Task { [weak self] in
            try? await clock.sleep(seconds: MacTotalsKeeper.syncRecheck)
            await self?.recheckMacTotals()
        }
    }

    private func recheckMacTotals() {
        macTotalsRecheck = nil
        updateMacTotals()
    }

    /// The snapshot once no Mac Totals pass or deletion runs (at once when none does).
    public func waitForMacTotals() async -> Snapshot {
        while true {
            if let pass = macTotalsPass {
                await pass.value
            } else if !macTotalsTurnOffs.isEmpty {
                let turnOffs = macTotalsTurnOffs
                macTotalsTurnOffs = []
                for turnOff in turnOffs { await turnOff.value }
            } else {
                return snapshot
            }
        }
    }

    // MARK: 4. Login Sync

    private func noteRoundStart() {
        let now = environment.clock.now()
        let continues = lastRoundAt.map { now >= $0 && now.timeIntervalSince($0) <= LoginSyncPlan.gap } ?? false
        if !continues { roundsSince = now }
        lastRoundAt = now
    }

    private func noteLoginSyncSettings(_ settings: AppSettings) {
        loginSyncOn = settings.loginSyncAtWork
        loginSyncShares = settings.loginSyncShares
        receivesLogin = loginSyncShares ? Set(settings.accounts.filter(\.value.receivesLogin).keys) : []
    }

    /// What the credential step of this round knows of Login Sync; nil while it is off.
    private func loginSyncRound() -> LoginSyncRound? {
        guard loginSyncWorks else { return nil }
        let key = LoginSyncKeyUse(sharing: loginSyncShares, environment: environment).key
        let now = environment.clock.now()
        let fresh = loginSync.map { state in
            guard state.status == .ready, !state.writeFailed, let readAt = state.readAt else { return false }
            return now >= readAt && now.timeIntervalSince(readAt) <= LoginSyncPlan.fresh
        } ?? false
        let settled = roundsSince.map { now.timeIntervalSince($0) >= LoginSyncPlan.settle } ?? false
        return LoginSyncRound(key: key, macID: MacTotalsMac.this(environment)?.id, others: loginSync?.others ?? [], fresh: fresh, settled: settled, receives: receivesLogin)
    }

    /// Before the credential step, when the other Macs' files were not read
    /// lately (a launch, a wake): a pass first, so a login another Mac renewed
    /// meanwhile is taken in this round, before Codex here can present the
    /// spent one. It waits on no download: a file iCloud has not brought is
    /// asked for and skipped (`LoginSyncKeeper`).
    private func readLoginSyncIfStale() async {
        guard loginSyncWorks else { return }
        let now = environment.clock.now()
        if let readAt = loginSync?.readAt, now >= readAt, now.timeIntervalSince(readAt) <= LoginSyncPlan.fresh { return }
        updateLoginSync()
        if let pass = loginSyncPass { await pass.value }
    }

    /// Starts a pass while Login Sync is at work, or deletes this Mac's file
    /// once Mac Totals was turned off (or the last Codex login went). With
    /// the key taken back ("Remove Key") the pass writes the file again with
    /// fingerprints alone, no key check and no sealed login. Never awaited, as
    /// Mac Totals' pass is not; one asked for while one runs follows it, once.
    private func updateLoginSync() {
        guard loginSyncWorks else {
            var changed = false
            if loginSync != nil {
                loginSync = nil
                loginSyncAgain = false
                for index in accounts.indices { accounts[index].loginSync = nil }
                let keeper = loginSyncKeeper
                let environment = environment
                loginSyncTurnOffs.append(Task.detached(priority: .utility) { await keeper.turnOff(environment: environment) })
                changed = true
            }
            // Looks only at the local key file, never at iCloud Drive.
            let keyLeft = loginSyncOn && LoginSyncKeyUse(sharing: loginSyncShares, environment: environment).state == .unused
            if keyLeft != keyLeftWithoutPass {
                keyLeftWithoutPass = keyLeft
                changed = true
            }
            if changed { publish() }
            return
        }
        keyLeftWithoutPass = false
        let key = LoginSyncKeyUse(sharing: loginSyncShares, environment: environment)
        if loginSync == nil {
            loginSync = LoginSyncState(status: .checking, key: key.state)
            publish()
        } else if loginSync?.key != key.state {
            loginSync?.key = key.state
            publish()
        }
        guard loginSyncPass == nil else {
            loginSyncAgain = true
            return
        }
        let input = LoginSyncInput(key: key, logins: accounts
            .filter { $0.provider == .codex && !$0.isCopy && !$0.isCopyUnconfirmed }
            .map { LoginSyncInput.Login(home: $0.home, receives: receivesLogin.contains($0.home)) })
        let keeper = loginSyncKeeper
        let environment = environment
        loginSyncPass = Task.detached(priority: .utility) { [weak self] in
            let state = await keeper.pass(input, environment: environment)
            await self?.finishLoginSyncPass(state)
        }
    }

    private func finishLoginSyncPass(_ state: LoginSyncState) {
        loginSyncPass = nil
        // Turned off while it ran: off it stays.
        guard loginSync != nil else { return }
        loginSync = state
        publish()
        if loginSyncAgain {
            loginSyncAgain = false
            updateLoginSync()
        }
    }

    /// The snapshot once no Login Sync pass or deletion runs (at once when none does).
    public func waitForLoginSync() async -> Snapshot {
        while true {
            if let pass = loginSyncPass {
                await pass.value
            } else if !loginSyncTurnOffs.isEmpty {
                let turnOffs = loginSyncTurnOffs
                loginSyncTurnOffs = []
                for turnOff in turnOffs { await turnOff.value }
            } else {
                return snapshot
            }
        }
    }

    // MARK: 5. price table

    private func updatePriceTable() async {
        guard let priceKeeper else { return }
        let modelsInUse = Set(tokenLedger?.rows.keys.map(\.model) ?? []).union(MacTotalsSum.models(macTotals))
        (priceTable, priceTableStatus) = await priceKeeper.update(modelsInUse: modelsInUse, environment: environment)
    }

    // MARK: persistence

    /// What this run read since stays over what the file holds.
    private func loadStoredReadingsIfNeeded() {
        guard stored == nil || storedCameBackEmpty else { return }
        let onDisk = ReadingStore(environment: environment).load()
        storedCameBackEmpty = onDisk.isEmpty
        stored = onDisk.merging(stored ?? [:]) { _, kept in kept }
    }

    private func saveReadings() {
        var readings = stored ?? [:]
        for account in accounts {
            if let reading = account.reading { readings[account.id] = reading }
        }
        guard readings != stored else { return }
        stored = readings
        ReadingStore(environment: environment).save(readings)
    }
}
