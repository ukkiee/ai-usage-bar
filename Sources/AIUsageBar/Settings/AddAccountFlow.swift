import AppKit
import Observation
import SwiftUI
import UsageCore
import UsageAdapters

/// Runs a new account's login and "Sign In Again" for the panel's screens: the
/// name screen's form, then the login screen with the CLI's link and the code
/// typed for it. UsageCore checks, plans and logs in; this only keeps the
/// screens' state and starts what it decided. The app owns one for as long as it runs, so a login
/// goes on while the panel is closed and its screen shows it again on the
/// next opening (`PanelNavigation.reopen`).
@MainActor
@Observable
final class AddAccountFlow {
    private enum Mode {
        case new(NewAccountForm)
        /// The Account logged in again, and what its screen shows.
        case relogin(AccountSnapshot, AddAccountSheet)
    }

    private var mode: Mode?
    /// The login whose CLI runs now, if any.
    private(set) var running: PanelLogin?
    /// Why the last folder picked for "Add Existing Folder…" was refused.
    var folderRefusal: String?
    /// The login screen's own state: the link read, the code field.
    private(set) var loginScreen: LoginScreen?
    /// Told when the form or login is dropped: after a login, or the X. Its
    /// screens have nothing left to show then.
    @ObservationIgnored var onClose: (PanelLogin) -> Void = { _ in }
    /// Told when a login ends other than by the X, before its screens close
    /// on a login and after its screen shows a failure, so the panel can
    /// show the result.
    @ObservationIgnored var onEnded: (PanelLogin, PanelLoginEnd) -> Void = { _, _ in }
    /// Told when a login's CLI starts, so the panel shows its login screen.
    @ObservationIgnored var onStarted: (PanelLogin) -> Void = { _ in }
    /// Carries the code to the running CLI. Never logged.
    @ObservationIgnored private var conversation: LoginConversation?
    /// Tells a late progress report of an earlier login from the current one.
    @ObservationIgnored private var conversationID = UUID()
    @ObservationIgnored private let environment: UsageCore.Environment
    @ObservationIgnored private let state: AppState
    @ObservationIgnored private let engine: UsageEngine
    @ObservationIgnored private var login: Task<Void, Never>?
    /// Tells the end of the login now running from one the X already let go.
    @ObservationIgnored private var loginID = UUID()
    @ObservationIgnored private var checking: Task<Void, Never>?
    /// The press whose sign-out of a left login the name screen may show.
    @ObservationIgnored private var clearingScreen = LeftoverClearingScreen()
    /// The folder the last CLI ran in: a switch between the browser and the
    /// device code runs in the same one.
    @ObservationIgnored private var runningHome: String?
    /// The new Account's folder of the login now running, which moves the
    /// folder it made to the Trash when the login ends without one.
    @ObservationIgnored private var newFolder: NewAccountFolder?
    /// "Sign In Again"'s runs since its button was pressed: a switch's run
    /// tells the login of the run it replaced instead of starting a CLI.
    @ObservationIgnored private var reloginRuns: ReloginRuns?

    /// What the login screen shows.
    var sheet: AddAccountSheet? {
        switch mode {
        case .new(let form): form.sheet
        case .relogin(_, let sheet): sheet
        case nil: nil
        }
    }

    init(environment: UsageCore.Environment, state: AppState, engine: UsageEngine) {
        self.environment = environment
        self.state = state
        self.engine = engine
    }

    /// "Add Account"'s service list opened afresh.
    func openAddAccount() {
        guard login == nil else { return }
        folderRefusal = nil
    }

    /// A service picked: its name screen, with the next free name in the field.
    /// A form it replaces is let go first, as the name screen's ‹ does.
    func startNew(_ provider: Provider) {
        guard login == nil else { return }
        leaveForm()
        folderRefusal = nil
        loginScreen = nil
        mode = .new(NewAccountForm(provider: provider))
        check(provider: provider, name: AccountCreation(environment: environment).nextFreeName(provider, accounts: state.snapshot.accounts))
    }

    /// The "Sign In Again" screen, ready: its button starts the CLI (`logIn`).
    /// Codex's CLI drops the folder's login as soon as it starts, so opening
    /// the screen starts nothing.
    func relogin(_ id: String) {
        guard let account = state.snapshot.accounts.first(where: { $0.id == id }), login == nil else { return }
        // The form it replaces is let go as the name screen's ‹ does.
        leaveForm()
        let found = CLILogin(environment: environment).findCommand(account.provider) != nil
        let sheet = AddAccountScreens.relogin(account, homeDirectory: environment.homeDirectory, commandFound: found)
        mode = .relogin(account, sheet)
        loginScreen = LoginScreen(provider: account.provider, title: sheet.title)
    }

    func setName(_ name: String) {
        // The name a left login is being signed out for stays until that ends.
        guard sheet?.phase != .clearingLeftoverLogin else { return }
        check(provider: sheet?.provider ?? .claude, name: name)
    }

    /// Off the name screen, whichever way (`PanelNavigation.leavesNameInput`):
    /// a press waiting or checking is let go and starts no CLI, and the
    /// folders its tries made are judged. A login already started goes on.
    func leaveNameScreen() {
        guard login == nil else { return }
        leaveForm()
    }

    private func leaveForm() {
        letGoOfPress()
        checking = nil
        guard case .new(var form) = mode else { return }
        judge(form.leave())
        mode = nil
    }

    /// Folders tries made but could not finish, judged as the flow leaves.
    private func judge(_ folders: [MadeFolder]) {
        guard !folders.isEmpty else { return }
        let creation = AccountCreation(environment: environment)
        let maker = Self.maker
        let listed: @Sendable () async -> [AccountSnapshot] = { [weak self] in await self?.listedAccounts() ?? [] }
        Task {
            for folder in folders {
                _ = await NewAccountFolder.endWithoutLogin(folder, creation: creation, maker: maker, accounts: listed)
            }
        }
    }

    /// A folder a sign-out made for a press that then made nothing in it is
    /// judged as a flow's end judges the folder it made.
    private func judgeSignedOut(_ folder: NewAccountFolder) {
        if let made = folder.madeFolder { judge([made]) }
    }

    /// Makes the new Account's folder and links, and moves a folder the flow
    /// made to the user's Trash when it ends without a login.
    private static let maker = LocalAccountFolderMaker(trash: SystemFolderTrash())

    /// Each edit checks the name and the folder again; `NewAccountForm` keeps
    /// only the answer for the edit the screen shows. After a failed try the
    /// plan is made anew from what `NewAccountFolder` left: the folder and its
    /// links again if it went to the Trash, else only the links still missing, with
    /// the failure kept on the screen.
    private func check(provider: Provider, name: String, keeping phase: AddAccountSheet.Phase = .editing) {
        guard case .new(var form) = mode else { return }
        letGoOfPress()
        let accounts = state.snapshot.accounts
        let edit = form.edit(provider: provider, name: name, accounts: accounts)
        mode = .new(form)
        let creation = AccountCreation(environment: environment)
        checking = Task {
            let fresh = await creation.sheet(provider: provider, name: name, accounts: accounts, phase: phase)
            guard !Task.isCancelled, case .new(var form) = mode, form.accept(fresh, for: edit) else { return }
            mode = .new(form)
        }
    }

    /// "Continue", or "Sign In with Browser" on the login screen.
    func logIn() { logIn(.browser) }

    /// "Sign In with Device Code" (Codex only). On the "Sign In Again" screen nothing ran
    /// before this press: Codex's CLI drops the folder's login as it starts.
    func useDeviceCode() {
        guard loginScreen?.hasDeviceCodeOption == true else { return }
        logIn(.deviceCode)
    }

    private func logIn(_ method: LoginMethod) {
        if login != nil {
            // A switch while a CLI runs: it ends behind the screen, and
            // `CLILogin` starts the next one in the folder only after its group.
            guard let screen = loginScreen, screen.method != method, let home = runningHome else { return }
            // Taken before the running one is let go, so its end does not end the flow.
            var next: (NewAccountFolder, NewAccountFolder.Run)?
            if let newFolder {
                guard let run = newFolder.beginRun() else { return }
                next = (newFolder, run)
            }
            stopRunning()
            run(screen.provider, home: home, method: method, folder: next)
            return
        }
        switch mode {
        case .relogin(let account, let sheet):
            if sheet.canLogIn {
                newFolder = nil
                reloginRuns = ReloginRuns(cli: CLILogin(environment: environment), provider: account.provider, home: account.home,
                                          setsAsideLogin: account.isSharedWithOtherMacs)
                run(account.provider, home: account.home, method: method)
            }
        case .new(let form):
            guard form.sheet.phase != .clearingLeftoverLogin, let pressed = form.submission else { return }
            let creation = AccountCreation(environment: environment)
            let accounts = state.snapshot.accounts
            letGoOfPress()
            // The folder is checked again on the press: a login may have
            // appeared in it, or the CLI gone, since the form was checked.
            let path = creation.folder(pressed.provider, name: pressed.name)
            if NewAccountFolder.isEarlierFlowOpen(at: path) {
                var waiting = form
                waiting.waitForEarlierFlow(pressed)
                mode = .new(waiting)
            }
            checking = Task {
                // The X of the try before may still be moving this folder away.
                await NewAccountFolder.waitForEarlierFlows(at: path)
                if !Task.isCancelled, case .new(var form) = mode {
                    form.endWait()
                    mode = .new(form)
                }
                let fresh = await creation.sheet(provider: pressed.provider, name: pressed.name, accounts: accounts)
                guard !Task.isCancelled, login == nil, case .new(let checked) = mode else { return }
                let folder = NewAccountFolder(creation: creation, maker: Self.maker)
                // A login left at the path is signed out before anything is
                // made; the sheet shows it only while the CLI runs.
                if fresh.canLogIn, let next = fresh.plan, checked.loginPlan != nil {
                    let press = clearingScreen.begin()
                    let cleared = await folder.clearLeftoverLogin(before: next, clearing: { [weak self] in
                        await self?.showClearing(press, started: true)
                    })
                    showClearing(press, started: false)
                    guard !Task.isCancelled, login == nil, case .new(var form) = mode else {
                        judgeSignedOut(folder)
                        return
                    }
                    if case .notCleared = cleared {
                        form.loginFailed(AddAccountSheet.leftoverNotCleared)
                        mode = .new(form)
                        recheck(keeping: form.sheet.phase)
                        return
                    }
                }
                guard case .new(var form) = mode else { return }
                do {
                    // The Accounts listed by now: one listed while the check waited counts.
                    let plan = try form.startLogin(after: fresh, for: pressed, accounts: state.snapshot.accounts, creation: creation, maker: folder)
                    mode = .new(form)
                    if let plan, let first = folder.beginRun() {
                        newFolder = folder
                        run(plan.provider, home: plan.folder, method: method, folder: (folder, first))
                    } else {
                        judgeSignedOut(folder)
                    }
                } catch {
                    NSLog("add account: could not make \(fresh.plan?.folder ?? ""): \(error)")
                    mode = .new(form)
                    recheck(keeping: form.sheet.phase)
                }
            }
        case nil:
            return
        }
    }

    /// The X: closes the screens at once. A running login is cancelled and
    /// ends its CLI's group behind them; `CLILogin` starts no other CLI in the
    /// same folder until that is done, and whatever the login found is dropped.
    func cancel() {
        if login != nil {
            stopRunning()
            running = nil
        }
        newFolder = nil
        close()
    }

    /// Lets the running login go: it ends its CLI's group behind the screens
    /// and whatever it finds is dropped.
    private func stopRunning() {
        loginID = UUID()
        login?.cancel()
        login = nil
        conversation = nil
    }

    func setCode(_ code: String) { loginScreen?.code = code }

    /// Sends the field's code once to the running CLI and empties the field.
    func sendCode() {
        guard var screen = loginScreen, let conversation else { return }
        screen.sendCode(to: conversation)
        loginScreen = screen
    }

    func paste(_ text: String) {
        guard var screen = loginScreen, let conversation else { return }
        screen.paste(text, to: conversation)
        loginScreen = screen
    }

    private func setPhase(_ phase: AddAccountSheet.Phase) {
        switch mode {
        case .new(var form):
            form.setPhase(phase)
            mode = .new(form)
        case .relogin(let account, var sheet):
            sheet.phase = phase
            mode = .relogin(account, sheet)
        case nil:
            break
        }
    }

    /// A press waiting or checking is let go: its task stops, and its sign-out
    /// of a left login no longer reaches any sheet.
    private func letGoOfPress() {
        checking?.cancel()
        clearingScreen.letGo()
    }

    /// The one place a sign-out of a left login reaches the name screen: only
    /// for the press it still keeps, and only on a new-account form.
    private func showClearing(_ press: UUID, started: Bool) {
        guard case .new(let form) = mode else { return }
        var next = form
        if started { clearingScreen.started(press, on: &next) } else { clearingScreen.ended(press, on: &next) }
        if next != form { mode = .new(next) }
    }

    /// The Accounts listed now, for the look just before a new Account's CLI.
    private func listedAccounts() -> [AccountSnapshot] { state.snapshot.accounts }

    /// `folder`: a new Account's folder and this CLI's run in it.
    private func run(_ provider: Provider, home: String, method: LoginMethod = .browser, folder: (NewAccountFolder, NewAccountFolder.Run)? = nil) {
        setPhase(.running)
        running = current
        runningHome = home
        var screen = loginScreen ?? LoginScreen(provider: provider)
        screen.begin(method: method)
        loginScreen = screen
        let id = UUID()
        conversationID = id
        // Changes told from two threads may land here in either order: the
        // screen takes the conversation's latest progress, never the one told.
        let conversation = LoginConversation { [weak self] _ in
            Task { @MainActor in
                guard let self, self.conversationID == id, let current = self.conversation else { return }
                self.loginScreen?.show(progressOf: current)
            }
        }
        self.conversation = conversation
        if let current { onStarted(current) }
        // A new Account's folder is looked at again just before each CLI,
        // a switch between the two ways too; "Sign In Again" logs in over its own.
        let cli = CLILogin(environment: environment)
        let reloginRuns = reloginRuns ?? ReloginRuns(cli: cli, provider: provider, home: home)
        let runID = UUID()
        loginID = runID
        let listed: @Sendable () async -> [AccountSnapshot] = { [weak self] in await self?.listedAccounts() ?? [] }
        login = Task {
            let outcome: CLILoginOutcome
            if let (flow, run) = folder {
                // `NewAccountFolder` decides what a run's end means: a login of
                // any of the flow's runs, a switch's run that replaced it, or the
                // flow's end once its folder is judged.
                let step = await flow.run(run, provider: provider, method: method, cli: cli, accounts: listed, conversation: conversation)
                // The X let this flow go.
                guard newFolder === flow else { return }
                switch step {
                case .continues: return
                case .loggedIn:
                    // A switch's run may still wind down: it is let go. This
                    // run is never cancelled here, as the new Account's first
                    // read below runs in it and would end as a cancelled request.
                    if loginID != runID { stopRunning() }
                    newFolder = nil
                    outcome = .loggedIn
                case .ended(let last, _):
                    newFolder = nil
                    outcome = last
                }
            } else {
                outcome = await reloginRuns.run(method: method, conversation: conversation)
                // The X closed the screens already, and another login may run now.
                guard loginID == runID else { return }
            }
            login = nil
            running = nil
            self.conversation = nil
            let finished = current
            switch outcome {
            case .loggedIn:
                if let finished { onEnded(finished, .loggedIn) }
                close()
                do {
                    if try AccountRemoval(environment: environment).afterLogin(outcome, home: home) {
                        state.settings = SettingsStore(environment: environment).load()
                    }
                } catch {
                    // Off the list for this run all the same; the next settings
                    // write saves it (`SettingsStore.returnFolder`).
                    environment.log.log("login: could not save \(home) off the removed folders: \(error)")
                    state.settings = SettingsStore(environment: environment).load()
                }
                // The engine sends the snapshots this makes to the app itself.
                _ = await engine.rediscover(reading: home)
            case .cancelled:
                // Only the X cancels: it leaves the screens.
                close()
            case .commandMissing:
                ended(.failed(AddAccountSheet.commandMissing(provider)), commandFound: false)
                if let finished { onEnded(finished, .failed) }
            case .failed(let reason):
                ended(.failed(reason), commandFound: true)
                if let finished { onEnded(finished, .failed) }
            }
        }
    }

    /// A try that ended without a login. The new-account form drops its plan
    /// and is checked again, which keeps the button off while the CLI is
    /// missing; the "Sign In Again" screen turns its button off then too.
    private func ended(_ phase: AddAccountSheet.Phase, commandFound: Bool) {
        switch mode {
        case .new(var form):
            if case .failed(let reason) = phase { form.loginFailed(reason) }
            mode = .new(form)
            recheck(keeping: phase)
        case .relogin(let account, var sheet):
            if !commandFound {
                sheet = .relogin(account, homeDirectory: environment.homeDirectory, commandFound: false)
            } else {
                sheet.phase = phase
            }
            mode = .relogin(account, sheet)
        case nil:
            break
        }
    }

    private func recheck(keeping phase: AddAccountSheet.Phase) {
        guard let sheet else { return }
        setPhase(phase)
        check(provider: sheet.provider, name: sheet.name, keeping: phase)
    }

    private var current: PanelLogin? {
        switch mode {
        case .new: .newAccount
        case .relogin(let account, _): .relogin(account.id)
        case nil: nil
        }
    }

    private func close() {
        letGoOfPress()
        // A folder a try made but could not finish is judged as the flow leaves.
        if case .new(var form) = mode { judge(form.leave()) }
        let closed = current
        mode = nil
        loginScreen = nil
        conversation = nil
        conversationID = UUID()
        if let closed { onClose(closed) }
    }
}
