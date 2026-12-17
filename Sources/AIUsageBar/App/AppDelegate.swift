import AppKit
import UsageCore
import UsageAdapters

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private var statusItem: StatusItemController?
    private var panel: PanelController?
    private var scheduler: RefreshScheduler?
    private var engine: UsageEngine?
    private var settings: SettingsStore?
    private var addAccount: AddAccountFlow?
    private var updates: UpdateController?
    private var environment: UsageCore.Environment?
    private let loginItem = SystemLoginItem()
    private var wakeObserver: NSObjectProtocol?
    /// The one `main` locked the state folder with.
    private let liveEnvironment: UsageCore.Environment
    /// False when `main` could not make or open the state folder's lock.
    private let renewsLogins: Bool
    /// Accounts whose removal has not ended, by id: their screen offers no
    /// second one meanwhile, the panel closed and opened again included.
    private var removing: Set<String> = []

    init(environment: UsageCore.Environment, renewsLogins: Bool) {
        liveEnvironment = environment
        self.renewsLogins = renewsLogins
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let environment = liveEnvironment
        self.environment = environment
        let engine = UsageEngine(environment: environment, priceTable: PriceTableSource(bundled: BundledPriceTable.data()), renewsLogins: renewsLogins)
        self.engine = engine
        let settings = SettingsStore(environment: environment)
        self.settings = settings
        LaunchAtLogin.firstLaunch(item: loginItem, store: settings)
        state.settings = settings.load()
        state.launchAtLogin = loginItem.isEnabled

        statusItem = StatusItemController(state: state)
        EditMenu.install()
        // Owned here, not by a screen: a login goes on while the panel is closed.
        let addAccount = AddAccountFlow(environment: environment, state: state, engine: engine)
        self.addAccount = addAccount
        let updates = UpdateController(environment: environment, state: state) { [weak self, weak addAccount] in
            UpdateBusy.of(loginRunning: addAccount?.running != nil, removalRunning: !(self?.removing.isEmpty ?? true))
        }
        self.updates = updates
        let panel = PanelController(
            state: state,
            flow: addAccount,
            timeZone: { environment.timeZone },
            settingsActions: settingsActions(),
            // Each change reaches the app as a snapshot through the scheduler.
            resetCredits: ResetCreditActions(
                load: { id in Task { _ = await engine.loadResetCredits(id) } }
            ),
            onRefresh: { [weak self] in self?.refreshNow() },
            onUpdatePress: { [weak updates] in updates?.press($0) },
            onPickChartUnit: { [weak self] unit in self?.changeSettings { $0.chartUnit = unit } },
            onFolderPicked: { [weak self] path in self?.addExistingFolder(path) }
        )
        addAccount.onClose = { [weak panel] in panel?.loginClosed($0) }
        addAccount.onStarted = { [weak panel] in panel?.loginStarted($0) }
        addAccount.onEnded = { [weak panel] in panel?.loginEnded($0, $1) }
        statusItem?.onClick = { [weak self] button in
            // The system may have changed the login item since the last opening.
            self?.state.launchAtLogin = self?.loginItem.isEnabled ?? false
            panel.toggle(from: button)
        }
        self.panel = panel

        // The one way a snapshot reaches the app: every change the engine
        // makes, whoever asked for it, in order. The main queue keeps that
        // order; a Task per snapshot would not promise it.
        let state = state
        let scheduler = RefreshScheduler(engine: engine, clock: environment.clock, onSnapshot: { snapshot in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { state.snapshot = snapshot }
            }
        }, afterRound: { [weak updates] in await updates?.checkIfDue() })
        self.scheduler = scheduler

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { await scheduler.systemDidWake() }
        }

        Task {
            // The stored readings first, so the menu bar has values before the
            // network answers. A wake, a settings change or a new discovery
            // asked for before the restore ends waits for it in the engine.
            _ = await engine.restore()
            await updates.launched()
            await scheduler.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    /// The panel's refresh button and ⌘R. A press during a refresh joins it; one
    /// during another job (reading an Account shown or found again) refreshes
    /// once that job ends, and presses meanwhile make one refresh between them.
    func refreshNow() {
        guard let scheduler else { return }
        Task { await scheduler.refreshNow() }
    }

    /// The one way the app changes its settings: through the store's locked
    /// read-change-write, then the engine applies them to the Accounts (and
    /// reads an Account shown again at once).
    /// A key button of "Codex 로그인 사본" (`LoginSyncConsent`); the engine takes
    /// the key and the consent up at once. False when it failed. After a
    /// failure too the settings are read again and the engine told: the key
    /// file may have changed before the setting failed to.
    private func changeLoginSyncKey(_ change: (LoginSyncConsent) throws -> AppSettings) -> Bool {
        guard let environment, let settings, let engine else { return false }
        defer { Task { _ = await engine.settingsChanged() } }
        do {
            state.settings = try change(LoginSyncConsent(environment: environment, settings: settings))
            return true
        } catch {
            NSLog("login sync: \(error)")
            state.settings = settings.load()
            return false
        }
    }

    /// Marked concealed, so clipboard managers that honour it keep no copy.
    private static func putOnClipboard(_ key: LoginSyncKey) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(key.text, forType: .string)
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }

    func changeSettings(_ change: (inout AppSettings) -> Void) {
        guard let settings, let engine else { return }
        do {
            state.settings = try settings.update(change)
        } catch {
            NSLog("settings: could not save: \(error)")
            return
        }
        Task { _ = await engine.settingsChanged() }
    }

    /// A folder picked with "Add Existing Folder…": added when it holds a login and
    /// is no Account yet, else the add-account screen says why not.
    private func addExistingFolder(_ path: String) {
        guard let environment, let settings, let engine, let flow = addAccount else { return }
        let state = state
        flow.folderRefusal = nil
        Task { @MainActor in
            let check = await AccountCreation(environment: environment).checkExistingFolder(path, accounts: state.snapshot.accounts, settings: settings.load())
            switch check {
            case .accepted(let provider):
                do {
                    // A folder taken off before comes back off `removedFolders`.
                    state.settings = try settings.update { AccountRemoval(environment: environment).bringBack(path, as: provider, in: &$0) }
                } catch {
                    NSLog("settings: could not save: \(error)")
                    return
                }
                _ = await engine.rediscover(reading: path)
            case .refused(let reason):
                flow.folderRefusal = reason
            }
        }
    }

    private func account(_ id: String) -> AccountSnapshot? {
        state.snapshot.accounts.first { $0.id == id }
    }

    /// The folder the login now running works in, the one the Account
    /// screen's button and the removal both keep their hands off.
    private var loginFolder: String? {
        AccountRemoval.loginFolder(running: addAccount?.running, newAccountFolder: addAccount?.sheet?.plan?.folder, accounts: state.snapshot.accounts)
    }

    /// "Remove Account": the folder signed out and moved to the Trash, then the
    /// Account goes from the list, the menu bar, the totals and the chart once
    /// discovery runs again without it. The removal runs in a task of its own,
    /// so the panel closing does not stop it; a failure nobody sees then is in
    /// the log. `signsOut` false: "Remove Without Signing Out", offered once a
    /// sign-out failed. The home stays closed to login renewals until the
    /// Accounts are found again without it: a refresh round that found it
    /// before the removal would otherwise renew its login afterwards.
    private func removeAccount(_ id: String, signsOut: Bool = true) async -> RemovalResult? {
        guard let environment, let account = account(id), !removing.contains(id) else { return nil }
        removing.insert(id)
        defer { removing.remove(id) }
        RenewalGate.shared.close(account.home)
        let removal = AccountRemoval(environment: environment)
        let loginFolder = loginFolder
        let result = await Task {
            signsOut
                ? await removal.remove(account, trasher: SystemFolderTrash(), loginFolder: loginFolder)
                : removal.removeWithoutSignOut(account, trasher: SystemFolderTrash(), loginFolder: loginFolder)
        }.value
        if result != .removed { environment.log.log("removal: \(account.home): \(result)") }
        // Before the Account is forgotten: the discovery that drops it must
        // find its screen held already.
        panel?.removalEnded(id, result)
        let rediscovery = result.forgetsAccount ? forgetRemovedAccount(account) : nil
        Task {
            await rediscovery?.value
            RenewalGate.shared.open(account.home)
        }
        return result
    }

    /// Every removal that forgets an Account ends here: the settings read
    /// again, the Accounts found again without it, and its share out of the
    /// token ledger. An Account merely missing from a
    /// discovery never comes here, so the ledger keeps its share.
    @discardableResult
    private func forgetRemovedAccount(_ account: AccountSnapshot) -> Task<Void, Never>? {
        guard let settings, let engine else { return nil }
        state.settings = settings.load()
        return Task { _ = await engine.accountRemoved(account.id) }
    }

    private func settingsActions() -> SettingsActions {
        SettingsActions(
            setLaunchAtLogin: { [weak self] on in
                guard let self, let settings = self.settings else { return }
                do {
                    try LaunchAtLogin.set(on, item: self.loginItem, store: settings)
                } catch {
                    NSLog("settings: could not change the login item: \(error)")
                }
                self.state.settings = settings.load()
                self.state.launchAtLogin = self.loginItem.isEnabled
            },
            setMacTotals: { [weak self] on in self?.changeSettings { $0.macTotals = on } },
            checkUpdatesNow: { [weak self] in self?.updates?.checkNow() },
            makeLoginSyncKey: { [weak self] in
                let key = LoginSyncKey.generate()
                guard self?.changeLoginSyncKey({ try $0.use(key) }) == true else { return false }
                Self.putOnClipboard(key)
                return true
            },
            copyLoginSyncKey: { [weak self] in
                guard let environment = self?.environment, case .key(let key) = LoginSyncKeyStore(environment: environment).load() else { return false }
                Self.putOnClipboard(key)
                return true
            },
            pasteLoginSyncKey: { [weak self] in
                guard let key = LoginSyncKey(text: NSPasteboard.general.string(forType: .string) ?? "") else { return .notAKey }
                return self?.changeLoginSyncKey({ try $0.use(key) }) == true ? .used : .notSaved
            },
            useKeptLoginSyncKey: { [weak self] in self?.changeLoginSyncKey { try $0.useKept() } == true },
            removeLoginSyncKey: { [weak self] in self?.changeLoginSyncKey { try $0.remove() } == true },
            setReceivesLogin: { [weak self] id, on in self?.changeSettings { $0.accounts[id, default: AccountSettings()].receivesLogin = on } },
            move: { [weak self] ids, source, destination in
                self?.changeSettings { $0.moveAccounts(ids, fromOffsets: source, toOffset: destination) }
            },
            setShown: { [weak self] id, shown in self?.changeSettings { $0.setShown(shown, for: id) } },
            setName: { [weak self] id, name in self?.changeSettings { $0.setName(name, for: id) } },
            setBadge: { [weak self] id, badge in self?.changeSettings { $0.setBadge(badge, for: id) } },
            setDisplay: { [weak self] item, on in self?.changeSettings { $0.display[keyPath: item] = on } },
            setUsageShown: { [weak self] shown in self?.changeSettings { $0.display.usageShown = shown } },
            setResetTimes: { [weak self] times in self?.changeSettings { $0.display.resetTimes = times } },
            setModelLimit: { [weak self] id, window, on in self?.changeSettings { $0.setModelLimit(window, on: on, for: id) } },
            removalConfirmation: { [weak self] id in
                guard let self, let environment = self.environment, let account = self.account(id) else { return nil }
                return AccountRemoval(environment: environment).confirmation(for: account)
            },
            offersRemoval: { [weak self] id in
                guard let self, let environment = self.environment, let account = self.account(id) else { return false }
                return AccountRemoval(environment: environment).offersRemoval(account)
            },
            mayRemove: { [weak self] id in
                guard let self, let environment = self.environment, let account = self.account(id) else { return false }
                return !self.removing.contains(id) && AccountRemoval(environment: environment).mayRemove(account, loginFolder: self.loginFolder)
            },
            remove: { [weak self] id in await self?.removeAccount(id) },
            removeWithoutSignOut: { [weak self] id in await self?.removeAccount(id, signsOut: false) }
        )
    }
}
