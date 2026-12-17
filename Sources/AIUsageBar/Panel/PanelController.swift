import AppKit
import Observation
import SwiftUI
import UsageCore

/// A borderless, non-activating panel: it takes keys (Esc, ⌘R, ⌘Q, typing in
/// a text field) without bringing the app forward, as a menu does.
final class UsagePanel: NSPanel {
    var onEscape: () -> Void = {}
    /// Handles a ⌘ shortcut by its key; returns false to let it through.
    var onCommandKey: (String) -> Bool = { _ in false }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onEscape() }

    /// Esc with no field editing (one whose screen was moved away from)
    /// reaches the window itself, which would only beep.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == Self.escapeKey { return cancelOperation(nil) }
        super.keyDown(with: event)
    }

    /// The window draws a screen moved away from (`PanelRoot.leaving`).
    private var drawsLeavingPage: Bool {
        (contentView as? NSHostingView<PanelRoot>)?.rootView.leaving == true
    }

    /// A screen moved away from takes no keys: Return must not press its
    /// default button, nor typing reach its fields. Esc and ⌘ shortcuts are
    /// the panel's and still work. A click in a panel that lost key status
    /// (to the folder picker, say) makes it key again, so a text field
    /// clicked then takes the typing.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, drawsLeavingPage, event.keyCode != Self.escapeKey,
           !event.modifierFlags.contains(.command) {
            return
        }
        if event.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }

    static let escapeKey: UInt16 = 53

    /// ⌘C, ⌘V, ⌘X, ⌘A and ⌘Z of a text field. The app's edit menu
    /// (`EditMenu`) holds them too; this sends them straight to the field in
    /// case the menu is not asked while the app is not the active one.
    private static let editActions: [String: Selector] = [
        "c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:)), "x": #selector(NSText.cut(_:)),
        "a": #selector(NSText.selectAll(_:)), "z": Selector(("undo:")),
    ]

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, let key {
            if firstResponder is NSText, !drawsLeavingPage, let action = Self.editActions[key] {
                return NSApp.sendAction(action, to: nil, from: self)
            }
            if onCommandKey(key) { return true }
        }
        if flags == [.command, .shift], key == "z", firstResponder is NSText, !drawsLeavingPage {
            return NSApp.sendAction(Selector(("redo:")), to: nil, from: self)
        }
        // The page's own shortcuts (its default button) belong to the screen shown.
        if drawsLeavingPage { return false }
        return super.performKeyEquivalent(with: event)
    }
}

/// Opens the Usage Panel under the Menu-Bar Item and closes it on an outside
/// click, Esc or a second click on the item. It owns which screen the panel
/// shows (`PanelNavigation`) for as long as the app runs; the login a screen
/// started belongs to `AddAccountFlow`, which the app owns, so it goes on
/// while the panel is closed.
@MainActor
final class PanelController {
    private let state: AppState
    private let flow: AddAccountFlow
    private let onRefresh: () -> Void
    /// A button on the update line (`UpdateController.press`).
    private let onUpdatePress: (PanelUpdateLine.Press) -> Void
    private let onPickChartUnit: (ChartUnit) -> Void
    /// The settings screens' changes, which go through the app's one writer.
    private let settingsActions: SettingsActions
    /// A folder picked for "Add Existing Folder…".
    private let onFolderPicked: (String) -> Void
    private var navigation = PanelNavigation()
    /// The folder picker while it is up; there is at most one.
    private var picker: NSOpenPanel?
    /// Open Reset Credit lines.
    private let credits: ResetCreditsController
    /// The engine's time zone source, so the panel and the engine never date one
    /// moment in two zones after the system's changes.
    private let timeZone: () -> TimeZone
    private var panel: UsagePanel?
    private var hosting: NSHostingView<PanelRoot>?
    private weak var anchor: NSStatusBarButton?
    /// Where the item's window was last seen on each screen, for a panel
    /// opened on another screen's copy of the item.
    private var sightings = PanelPlacement.ItemSightings()
    private weak var watchedItemWindow: NSWindow?
    private var itemWindowWatch: [NSObjectProtocol] = []
    /// Where the click that opened the panel landed, in screen coordinates;
    /// nil when it opened without a mouse click (accessibility, keyboard).
    private var clickPoint: NSPoint?
    private var monitors: [Any] = []
    private var menuBarTap: MouseDownTap?
    /// The press that closed the panel on its mouse-down, so the item's
    /// action on the same press's mouse-up does not open it again; and a
    /// press in the item's column waiting for that action.
    private var press = PanelPress()
    /// Fires once a released column press has had its time for the item's
    /// action (`PanelPress.lapse`).
    private var lapseTimer: Timer?
    private var menuTracking: NSObjectProtocol?
    /// Closes the panel when the keys leave the app (`PanelKeyLoss`).
    private var keyWatch: PanelKeyWatch?
    private var ticker: Timer?
    private var isObserving = false
    /// True from the start of a close until the fade ends and the panel is
    /// off screen, or an open turns it back.
    private var isClosing = false
    /// Bumped by every open and close, so a fade's completion acts only if no
    /// later open or close came after it.
    private var motion = 0
    /// The window's least height while a slide between screens runs.
    private var hold = PanelSlideHold()
    /// The page on the window: while `hold` keeps the leaving screen, the
    /// page the window drew as the slide began, never made again.
    private var pages = PanelShownPage<AnyView>()
    /// Where the open panel hangs; taken again at every open.
    private var placement = PanelPlacement()

    /// `onPickChartUnit` saves the pick through the app's one settings writer.
    init(state: AppState, flow: AddAccountFlow, timeZone: @escaping () -> TimeZone, settingsActions: SettingsActions, resetCredits: ResetCreditActions, onRefresh: @escaping () -> Void, onUpdatePress: @escaping (PanelUpdateLine.Press) -> Void, onPickChartUnit: @escaping (ChartUnit) -> Void, onFolderPicked: @escaping (String) -> Void) {
        self.timeZone = timeZone
        self.state = state
        self.flow = flow
        self.settingsActions = settingsActions
        self.onRefresh = onRefresh
        self.onUpdatePress = onUpdatePress
        self.onPickChartUnit = onPickChartUnit
        self.onFolderPicked = onFolderPicked
        credits = ResetCreditsController(actions: resetCredits)
        credits.relayout = { [weak self] in self?.layout() }
        credits.line = { [weak self] id in self?.panelModel.accounts.first { $0.id == id }?.resetCreditLine }
    }

    /// A panel fading out is already closed: a click on the item then opens it again.
    var isOpen: Bool { panel?.isVisible == true && !isClosing }

    /// The item's action, on either button's mouse-up. The mouse-down of a
    /// click on the item or its column of the menu bar never closes the
    /// panel (`mouseDownFromMonitor`, `tapPressed`), so one click is one toggle
    /// however long the button is held. A press on the menu bar off the
    /// column closes the panel on its mouse-down and can still reach the
    /// item; `PanelPress` keeps it from opening the panel again.
    func toggle(from button: NSStatusBarButton) {
        switch press.itemAction(press: Self.pressNumber(NSApp.currentEvent), panelOpen: isOpen) {
        case .open: open(from: button)
        case .close: close()
        case .none: break
        }
    }

    func open(from button: NSStatusBarButton) {
        clickPoint = Self.isMouseClick(NSApp.currentEvent) ? NSEvent.mouseLocation : nil
        var start = navigation
        start.reopen(running: flow.running)
        open(from: button, on: start, takesKeys: true)
    }

    /// A login ended other than by the X (`PanelLoginEnd`). A closed panel
    /// opens on its result, where and as the last opening put it, leaving
    /// the keys with the frontmost app (the browser the login went to). An
    /// open panel stays as it is.
    func loginEnded(_ login: PanelLogin, _ end: PanelLoginEnd) {
        guard let anchor else { return }
        // Read before anything of the panel changes: a closing panel must
        // keep fading out when no opening follows.
        let itemPlaced = itemPlace() != nil
        guard let start = end.opening(login, from: navigation, panelOpen: isOpen, itemPlaced: itemPlaced) else { return }
        open(from: anchor, on: start, takesKeys: false)
    }

    /// `start`: the screens a closed panel opens on.
    private func open(from button: NSStatusBarButton, on start: PanelNavigation, takesKeys: Bool) {
        anchor = button
        watchItemWindow(button.window)
        if !isOpen {
            navigation = start
            // An Account may have left the list while the panel was closed.
            navigation.follow(state.snapshot, running: flow.running)
            credits.close()
            state.updates.panelOpened()
        }
        let panel = self.panel ?? makePanel()
        hold.cancel()
        placement.reopen()
        isClosing = false
        panel.ignoresMouseEvents = false
        motion += 1
        let current = motion
        let droppedKeys: Bool
        if let frame = fittedFrame() {
            droppedKeys = PanelMotion.open(panel, to: frame, reduceMotion: PanelMotion.reducesMotion, takesKeys: takesKeys) { [weak self] in
                MainActor.assumeIsolated {
                    // The content may have changed size while the panel slid in.
                    if let self, self.motion == current { self.layout() }
                }
            }
        } else {
            panel.alphaValue = 1
            droppedKeys = PanelMotion.show(panel, takesKeys: takesKeys)
        }
        stopWatching()
        watchClicks(besides: button.window)
        if droppedKeys { keyWatch?.skipsResign(of: panel) }
        observe()
        // "Updated Nm ago" and staleness move with the clock as well as the snapshot.
        ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
    }

    /// The folder picker is up: the panel stays open under it whatever the
    /// user clicks or presses.
    private var isHeldOpen: Bool { picker != nil }

    /// Outside clicks, Esc and the item all close through here, with one fade.
    /// While the panel is held open nothing closes; `raisingHeld` brings the
    /// picker forward instead, which a click in another app must not.
    func close(raisingHeld: Bool = true) {
        if isHeldOpen {
            if raisingHeld { raiseHeld() }
            return
        }
        stopWatching()
        credits.close()
        guard let panel, isOpen else { return }
        leaveNameInput(to: navigation.closed(running: flow.running))
        hold.cancel()
        isClosing = true
        // Clicks during the fade go to what is under the panel.
        panel.ignoresMouseEvents = true
        motion += 1
        let current = motion
        PanelMotion.close(panel) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.motion == current else { return }
                self.panel?.orderOut(nil)
                self.isClosing = false
            }
        }
    }

    /// Every way off the name screen, the panel closing too, ends its form
    /// here: a waiting press starts no CLI and its tries' folders are judged.
    private func leaveNameInput(to next: PanelNavigation) {
        if PanelNavigation.leavesNameInput(from: navigation, to: next, running: flow.running) { flow.leaveNameScreen() }
    }

    /// A login's screen goes once its login is done or dropped.
    func loginClosed(_ login: PanelLogin) {
        navigate(byChange: true) { $0.loginClosed(login) }
    }

    /// A login's CLI started: its login screen.
    func loginStarted(_ login: PanelLogin) {
        navigate { $0.loginStarted(login) }
    }

    private func raiseHeld() {
        NSApp.activate()
        picker?.makeKeyAndOrderFront(nil)
    }

    /// The folder picker for "Add Existing Folder…", over the panel and with the app
    /// brought forward so it takes the keys. The panel stays open and on the
    /// add-account screen meanwhile. Asking again while one is up brings that
    /// one forward.
    func pickFolder(from directory: String) {
        guard let panel else { return }
        if picker != nil { return raiseHeld() }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        // Account folders start with a dot.
        picker.showsHiddenFiles = true
        picker.directoryURL = URL(fileURLWithPath: directory)
        picker.prompt = localized("추가", en: "Add")
        picker.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        self.picker = picker
        NSApp.activate()
        picker.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.picker = nil
                if self.isOpen { panel.makeKey() }
                if response == .OK, let path = picker.url?.path { self.onFolderPicked(path) }
            }
        }
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        menuBarTap?.stop()
        menuBarTap = nil
        if let menuTracking { DistributedNotificationCenter.default().removeObserver(menuTracking) }
        menuTracking = nil
        keyWatch?.stop()
        keyWatch = nil
        ticker?.invalidate()
        ticker = nil
        lapseTimer?.invalidate()
        lapseTimer = nil
        recheckRemoval(on: nil)
    }

    private func makePanel() -> UsagePanel {
        let panel = UsagePanel(
            contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // macOS 26 draws a light rim along the shadow of a borderless window,
        // which shows as a border around the glass in dark mode (seen on 26.5
        // and 26.7; 27.0 draws none). The glass keeps its own edge without it.
        if #available(macOS 27, *) {
            panel.hasShadow = true
        } else if #available(macOS 26, *) {
            panel.hasShadow = false
        } else {
            panel.hasShadow = true
        }
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // Esc takes down a Reset Credit popover first, and the panel only after.
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if self.credits.isOpen { self.closeCredits() } else { self.close() }
        }
        panel.onCommandKey = { [weak self] key in
            switch key {
            case "r": self?.onRefresh(); return true
            case ",": self?.navigate { $0.openSettings() }; return true
            case "q": NSApp.terminate(nil); return true
            default: return false
            }
        }
        let hosting = NSHostingView(rootView: PanelRoot(screen: .usage, isForward: true, page: AnyView(EmptyView())))
        // The app sizes the window; SwiftUI must not. Such a hosting view
        // reports a fitting size of zero, so layout() measures each screen alone.
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        return panel
    }

    private var panelModel: PanelModel {
        PanelModel(snapshot: state.snapshot, now: Date(), timeZone: timeZone(), chartUnit: state.settings.chartUnit, display: state.settings.display, offModelLimits: state.settings.offModelLimits, homeDirectory: NSHomeDirectory(), updates: state.updates)
    }

    private var usageView: PanelView {
        PanelView(
            model: panelModel,
            logo: { BadgeIcon.image(for: $0, badge: $1) },
            background: .none,
            onRefresh: onRefresh,
            onOpenSettings: { [weak self] in self?.navigate { $0.openSettings() } },
            onQuit: { NSApp.terminate(nil) },
            onUpdatePress: onUpdatePress,
            onPickChartUnit: { [weak self] unit in
                guard let self, unit != self.state.settings.chartUnit else { return }
                self.onPickChartUnit(unit)
            },
            onRelogin: { [weak self] id in self?.startLogin(.relogin(id)) },
            openCredits: credits.open,
            onToggleCredits: { [weak self] id in
                self?.credits.toggle(id)
                // The panel keeps the keys (Esc, ⌘R) while the popover is up.
                self?.panel?.makeKey()
            },
            onCreditAnchor: { [weak self] id, view in self?.credits.anchor(id, view: view) }
        )
    }

    private func closeCredits() {
        credits.close()
        layout()
    }

    private var settingsModel: SettingsModel {
        SettingsModel(
            snapshot: state.snapshot, settings: state.settings, launchAtLogin: state.launchAtLogin,
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? localized("개발 빌드", en: "Development build"),
            homeDirectory: NSHomeDirectory(), now: Date(), updates: state.updates
        )
    }

    /// The app's changes, with the moves between screens added here.
    private var actions: SettingsActions {
        var actions = settingsActions
        // The version line's update button does what the usage screen's update line does.
        actions.pressUpdate = onUpdatePress
        actions.openAccount = { [weak self] id in self?.navigate { $0.show(.account(id)) } }
        actions.addAccount = { [weak self] in self?.openAddAccount() }
        actions.relogin = { [weak self] id in self?.startLogin(.relogin(id)) }
        actions.closeRemovalEnding = { [weak self] id in self?.navigate { $0.closeRemovalEnding(id) } }
        // Only the Account screen's card starts these: its screen is the one
        // whose card shows how the removal ended (`PanelNavigation.removalStarted`).
        let remove = actions.remove
        let removeWithoutSignOut = actions.removeWithoutSignOut
        actions.remove = { [weak self] id in
            self?.navigate { $0.removalStarted(id) }
            return await remove(id)
        }
        actions.removeWithoutSignOut = { [weak self] id in
            self?.navigate { $0.removalStarted(id) }
            return await removeWithoutSignOut(id)
        }
        return actions
    }

    /// The app runs one login at a time; asking for another shows the one running.
    private func startLogin(_ login: PanelLogin) {
        var next = navigation
        if next.startLogin(login, running: flow.running), case .relogin(let id) = login {
            flow.relogin(id)
        }
        navigate { $0 = next }
    }

    private func openAddAccount() {
        var next = navigation
        if next.openAddAccount(running: flow.running) { flow.openAddAccount() }
        navigate { $0 = next }
    }

    /// The screen shown, fitted to `maxHeight`, its height, and whether the
    /// screen still stands: false for a stand-in made because what the screen
    /// shows is gone (`PanelShownPage.next`).
    private func page(_ screen: PanelScreen, maxHeight: CGFloat) -> (page: AnyView, height: CGFloat, stands: Bool) {
        // `shows`: the values the page is made from, for `fits`; nil measures it every time.
        func sub(_ title: String, _ content: some View, showing shows: [any Equatable]? = nil, stands: Bool = true) -> (page: AnyView, height: CGFloat, stands: Bool) {
            let view = SubscreenView(title: title, content: AnyView(content), onBack: { [weak self] in
                self?.navigate { $0.back() }
            })
            let measure = { SubscreenView.fit(view, maxHeight: maxHeight) }
            let fit = if let shows { fits.fit(screen, showing: shows, maxHeight: maxHeight, measure: measure) } else { measure() }
            let (fitted, height) = SubscreenView.fitted(view, as: fit)
            return (AnyView(fitted), height, stands)
        }
        let logo: (Provider, String?) -> NSImage? = { BadgeIcon.image(for: $0, badge: $1) }
        switch screen {
        case .usage:
            // `openCredits` is the one value `usageView` sets besides the model.
            let view = usageView
            let fit = fits.fit(.usage, showing: [view.model, view.openCredits], maxHeight: maxHeight) {
                PanelView.fit(view, maxHeight: maxHeight)
            }
            let (content, size) = PanelView.fitted(view, as: fit)
            return (AnyView(content), size.height, true)
        case .settings:
            let model = settingsModel
            let emptyText = SettingsModel.emptyListText(state.snapshot)
            return sub(SettingsModel.title, SettingsScreenView(model: model, logo: logo, accountsEmptyText: emptyText, actions: actions), showing: [model, emptyText])
        case .account(let id):
            // A held screen draws the Account as its removal found it: the
            // forgotten settings would rename it, and the list soon drops it.
            let held = navigation.heldRemoval == id ? heldRow.flatMap { $0.id == id ? $0 : nil } : nil
            // A gone Account's screen slides away as `pages` kept it.
            guard let row = held ?? settingsModel.account(id) else {
                let settings = page(.settings, maxHeight: maxHeight)
                return (settings.page, settings.height, false)
            }
            // Gone from the list, its screen is on its way out even before
            // the observation moves the panel off it.
            let answers = Self.answered(actions, for: id, leaving: { [weak self] in
                guard let self else { return true }
                return self.navigation.screen != screen || self.settingsModel.account(id) == nil
            })
            return sub(row.name, AccountScreenView(row: row, actions: answers).id(id))
        case .addAccount:
            let flow = flow
            return sub(SettingsModel.addAccountTitle, AddAccountServiceView(
                folderRefusal: flow.folderRefusal,
                logo: { BadgeIcon.image(for: $0, badge: nil) },
                onPick: { [weak self] provider in
                    flow.startNew(provider)
                    self?.navigate { $0.show(.newAccountName(provider)) }
                },
                onAddFolder: { [weak self] in self?.pickFolder(from: NSHomeDirectory()) }
            ))
        case .newAccountName(let provider):
            // ‹ leaves through `navigate`, as every other way off it does.
            return sub(AddAccountScreens.nameTitle(provider), nameScreen, stands: flow.sheet.map { !$0.isRelogin } ?? false)
        case .newAccountLogin, .relogin:
            let (view, height) = LoginView.fitted(loginView, maxHeight: maxHeight)
            // `loginView` stands in a blank form once the flow holds no login.
            return (AnyView(view), height, flow.sheet != nil && flow.loginScreen != nil)
        }
    }

    /// The row of the Account whose screen `navigation` holds after its
    /// removal (`PanelNavigation.heldRemoval`), read as the removal ended.
    private var heldRow: SettingsAccountRow?

    /// A removal ended, before the app forgets anything of the Account: the
    /// screen may stay on it (`PanelNavigation.removalEnded`).
    func removalEnded(_ id: String, _ result: RemovalResult) {
        var next = navigation
        next.removalEnded(id, result, panelOpen: isOpen)
        if next.heldRemoval == id { heldRow = settingsModel.account(id) }
        navigate { $0 = next }
    }

    /// An Account's screen asks these while it draws. While its screen is
    /// the one shown they are asked afresh; once `leaving` says it was moved
    /// away from or its Account is gone, they keep the answers it last drew
    /// with: a page sliding out must not redraw without its "Remove Account", nor
    /// lose it to a redraw that comes before the move.
    static func answered(_ actions: SettingsActions, for id: String, leaving: @escaping () -> Bool) -> SettingsActions {
        var answered = actions
        var offers = actions.offersRemoval(id)
        var may = actions.mayRemove(id)
        answered.offersRemoval = { asked in
            guard asked == id else { return actions.offersRemoval(asked) }
            if !leaving() { offers = actions.offersRemoval(id) }
            return offers
        }
        answered.mayRemove = { asked in
            guard asked == id else { return actions.mayRemove(asked) }
            if !leaving() { may = actions.mayRemove(id) }
            return may
        }
        return answered
    }

    /// The open Account screen whose "Remove Account" waits for a login's process
    /// group, and the timer asking again. The group lets its folder go in
    /// the background, which nothing here observes, so the screen is fitted
    /// again once removal is allowed.
    private var removalRecheck: (id: String, timer: Timer)?

    private func recheckRemoval(on screen: PanelScreen?) {
        guard case .account(let id)? = screen, settingsActions.offersRemoval(id), !settingsActions.mayRemove(id) else {
            removalRecheck?.timer.invalidate()
            removalRecheck = nil
            return
        }
        if removalRecheck?.id == id { return }
        removalRecheck?.timer.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.isOpen, self.navigation.screen == .account(id) else { return self.recheckRemoval(on: nil) }
                if self.settingsActions.mayRemove(id) { self.layout() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        removalRecheck = (id, timer)
    }

    @ViewBuilder private var nameScreen: some View {
        if let sheet = flow.sheet, !sheet.isRelogin {
            let flow = flow
            AddAccountNameView(sheet: sheet, actions: AddAccountActions(
                setName: { flow.setName($0) },
                logIn: { flow.logIn() }
            ))
        }
    }

    /// The login screen of the login the flow holds; a blank one once it is
    /// closed. A login screen sliding away is the page `pages` kept.
    private var loginView: LoginView {
        let flow = flow
        let sheet = flow.sheet ?? AddAccountSheet(provider: .claude, name: "", folderText: "", hint: "", problem: nil, canLogIn: false)
        let screen = flow.loginScreen ?? LoginScreen(provider: sheet.provider)
        return LoginView(screen: screen, sheet: sheet, logo: { BadgeIcon.image(for: $0, badge: nil) }, actions: LoginActions(
            setCode: { flow.setCode($0) },
            sendCode: { flow.sendCode() },
            paste: { flow.paste(NSPasteboard.general.string(forType: .string) ?? "") },
            copyLink: {
                guard let link = flow.loginScreen?.link else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
            },
            openBrowser: {
                // The reader keeps only https links with a host.
                guard let link = flow.loginScreen?.link, let url = URL(string: link), url.scheme == "https" else { return }
                NSWorkspace.shared.open(url)
            },
            start: { flow.logIn() },
            useDeviceCode: { flow.useDeviceCode() },
            cancel: { flow.cancel() }
        ))
    }

    /// Every move between screens: the panel stays open, slides the screens
    /// and follows the new screen's height with its top edge fixed. The
    /// window grows at once to hold both screens and shrinks once the slide
    /// ends; between those, SwiftUI draws the height change (`PanelRoot`), so
    /// the content moves only sideways. The hold starts here, as the move is
    /// asked for: a layout before the slide's frame (the observation the
    /// move's own change sets off, say) still draws the leaving screen at its
    /// height (`PanelSlideHold`).
    /// `byChange`: a watched change took the screen away, so the page
    /// leaving is the one from before that change (`PanelShownPage`).
    private func navigate(byChange: Bool = false, _ change: (inout PanelNavigation) -> Void) {
        var next = navigation
        change(&next)
        guard next != navigation else { return }
        leaveNameInput(to: next)
        if next.screen != navigation.screen {
            // A popover points at a chip of the usage screen and leaves with it.
            credits.close()
            endPageEditing()
        }
        let leaving = hold.drawn(navigation.screen)
        navigation = next
        guard isOpen, let panel, let hosting, leaving != next.screen else { return layout() }
        pages.begin(hold: hold, byChange: byChange)
        let current = hold.begin(leaving: leaving, height: panel.frame.height)
        // The leaving screen keeps the transition it was last drawn with, so
        // it is drawn once more with the new direction before it leaves.
        if let frame = fittedFrame() {
            panel.setFrame(frame, display: false)
            hosting.layoutSubtreeIfNeeded()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, self.isOpen, self.hold.slides(current) else { return }
            guard let frame = self.fittedFrame(animatesScreen: true) else {
                if self.hold.failed(current) { self.layout() }
                return
            }
            panel.setFrame(frame, display: true)
            // The hold runs one whole transition from here: measuring the next
            // screen above may have taken a good part of one.
            guard let wait = self.hold.framed(current, at: ProcessInfo.processInfo.systemUptime) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, self.hold.end(current, at: ProcessInfo.processInfo.systemUptime) else { return }
                self.layout()
            }
        }
    }

    /// A field of the screen being left stops editing as the move begins:
    /// what was typed is already saved, and later keys (⌘Delete, a letter)
    /// must not reach a field sliding out, whose field editor would
    /// otherwise stay first responder through the slide and after it.
    private func endPageEditing() {
        guard let panel, let hosting, let editor = panel.firstResponder as? NSText, editor.isDescendant(of: hosting) else { return }
        if !panel.makeFirstResponder(nil) { panel.endEditing(for: nil) }
    }

    private func layout() {
        if let frame = fittedFrame() { panel?.setFrame(frame, display: true) }
        credits.refresh()
        prefit()
    }

    /// The usage screen's and Settings' fits as last measured. Only those
    /// two: an Account screen also draws what its actions answer (whether
    /// "Remove Account" is offered), which its row does not hold.
    private var fits = PanelFits<PanelPageFit>()

    /// While the panel rests, measures the screen a click most likely goes
    /// to next, Settings from the usage screen and back, so that the move
    /// finds its fit in `fits` and slides at once. It runs after the frame
    /// on the window is drawn.
    private func prefit() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen, self.hold.height == nil,
                  let spot = self.placement.spot(width: PanelView.width, under: { [self] in self.itemPlace() }) else { return }
            switch self.navigation.screen {
            case .usage: _ = self.page(.settings, maxHeight: spot.maxHeight)
            case .settings: _ = self.page(.usage, maxHeight: spot.maxHeight)
            default: break
            }
        }
    }

    /// Fits the screen shown (or `shown`) to the panel and returns where the
    /// panel goes: at the spot `placement` took under the item as it opened,
    /// as tall as its content up to the cap, or as the leaving screen's page
    /// as it was put on while a slide runs (`hold`, `pages`). The window stays put.
    private func fittedFrame(animatesScreen: Bool = false) -> NSRect? {
        guard panel != nil, let hosting,
              let spot = placement.spot(width: PanelView.width, under: { [self] in itemPlace() }) else { return nil }
        let shown = pages.next(navigation.screen, hold: hold) { page($0, maxHeight: spot.maxHeight) }
        let drawn = min(shown.height, spot.maxHeight)
        hosting.rootView = PanelRoot(screen: shown.screen, isForward: navigation.isForward, page: shown.page, height: drawn, reduceMotion: PanelMotion.reducesMotion, animatesScreen: animatesScreen, leaving: shown.screen != navigation.screen)
        recheckRemoval(on: shown.screen == navigation.screen ? shown.screen : nil)
        return spot.frame(width: PanelView.width, height: hold.windowHeight(content: drawn))
    }

    /// The item on screen and the visible frame of the screen it is on; nil
    /// while it is off its window (displays changing).
    private func itemPlace() -> (item: CGRect, visible: CGRect)? {
        guard let button = anchor, let window = button.window,
              let screen = window.screen ?? NSScreen.main else { return nil }
        let item = window.convertToScreen(button.convert(button.bounds, to: nil))
        if let own = window.screen { sightings.saw(item, onScreen: own.frame) }
        // With several displays the item shows in every menu bar, but its window
        // can report a screen other than the one clicked. The click wins then.
        return PanelPlacement.itemPlace(
            item: item,
            itemScreen: (screen.frame, screen.visibleFrame),
            screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) },
            click: clickPoint,
            seen: sightings
        )
    }

    /// Notes where the item is each time its window moves or resizes, also
    /// while the panel is closed: the window follows the active screen's menu
    /// bar, and a later opening on another screen needs where it was there.
    private func watchItemWindow(_ window: NSWindow?) {
        guard let window, window !== watchedItemWindow else { return }
        itemWindowWatch.forEach(NotificationCenter.default.removeObserver)
        watchedItemWindow = window
        noteSighting(of: window)
        itemWindowWatch = [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    if let window { self?.noteSighting(of: window) }
                }
            }
        }
    }

    private func noteSighting(of window: NSWindow) {
        guard let button = anchor, button.window === window, let screen = window.screen else { return }
        sightings.saw(window.convertToScreen(button.convert(button.bounds, to: nil)), onScreen: screen.frame)
    }

    /// Quartz's number for the mouse press behind `event`, shared by its
    /// mouse-down and mouse-up; nil for anything but a mouse click.
    private static func pressNumber(_ event: NSEvent?) -> Int64? {
        guard let event, isMouseClick(event) else { return nil }
        return quartzNumber(event)
    }

    /// The number the session tap and `toggle` read for the same press.
    private static func quartzNumber(_ event: NSEvent) -> Int64? {
        event.cgEvent?.getIntegerValueField(.mouseEventNumber)
    }

    private static func isMouseClick(_ event: NSEvent?) -> Bool {
        switch event?.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp: true
        default: false
        }
    }

    /// The popover, the panel, the item and every menu bar where they are on
    /// screen now.
    private func clickMap() -> PanelClickMap {
        let screens = NSScreen.screens
        var items: [CGRect] = []
        if let button = anchor, let window = button.window {
            let item = window.convertToScreen(button.convert(button.bounds, to: nil))
            items = PanelClickMap.itemAreas(item: item, itemScreen: window.screen?.frame, screens: screens.map(\.frame))
        }
        return PanelClickMap(
            popover: credits.frame,
            panel: panel?.frame,
            items: items,
            menuBars: PanelClickMap.menuBars(
                screens: screens.map { (frame: $0.frame, visible: $0.visibleFrame) },
                thickness: NSStatusBar.system.thickness
            )
        )
    }

    /// A mouse-down at the start of any app's menu tracking: only one on a
    /// menu bar off the item's column closes the panel here.
    private func menuBarClicked(at point: CGPoint, press number: Int64?) {
        guard isOpen, clickMap().place(of: point) == .onMenuBar else { return }
        closeOnMouseDown(press: number)
    }

    /// A mouse-down anywhere, seen by the session tap. One on a menu bar off
    /// the item's column closes the panel; one on the item or its column
    /// waits for the item's action. Every other click is the event
    /// monitors' to judge.
    private func tapPressed(at point: CGPoint, press number: Int64) {
        guard isOpen, press.mouseDown(on: clickMap().place(of: point), seenBy: .sessionTap, press: number) else { return }
        closeOnMouseDown(press: number)
    }

    /// A mouse-up, seen by the session tap: a column press still waiting for
    /// the item's action gets `PanelPress.grace` more.
    private func tapReleased() {
        keyWatch?.released()
        guard isOpen, let deadline = press.released(at: Self.clock()) else { return }
        lapseTimer?.invalidate()
        let timer = Timer(timeInterval: max(0, deadline - Self.clock()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.columnPressLapsed() }
        }
        // The item's button tracks its press in the event tracking mode.
        RunLoop.main.add(timer, forMode: .common)
        lapseTimer = timer
    }

    private func columnPressLapsed() {
        lapseTimer = nil
        guard case .close(let number) = press.lapse(at: Self.clock()), isOpen else { return }
        closeOnMouseDown(press: number)
    }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    /// The folder picker can hold the panel open; only a press that did
    /// close it is remembered.
    /// Only the close that took the panel down remembers its press: one
    /// coming while it is already closed or fading must not replace the
    /// press that did.
    private func closeOnMouseDown(press number: Int64?) {
        guard isOpen else { return }
        close(raisingHeld: false)
        if !isOpen { press.closed(by: number) }
    }

    /// Any click outside the panel closes it. The local monitor skips the
    /// item's window, but the item can sit in another screen's menu bar or be
    /// drawn by the system outside this process, and then its click reaches
    /// the global monitor; `mouseDownFromMonitor` leaves such a click to the
    /// item's own action on mouse-up.
    /// The system tracks the menu bar itself and hands neither monitor its
    /// clicks, so a session tap watches for them (`menuBarClicked`). Should
    /// the tap not be made, another app's menu starting to track (a menu
    /// title, a menu-bar item with a menu) still closes the panel.
    /// What a click in this process does follows `PanelClick`: in the panel
    /// off the open popover's chip it only closes the popover, and the click
    /// is dropped so no button under it acts. Esc while the popover holds the
    /// keys closes it.
    private func watchClicks(besides itemWindow: NSWindow?) {
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.mouseDownFromMonitor(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            let delivers = MainActor.assumeIsolated { self?.route(event, itemWindow: itemWindow) ?? true }
            return delivers ? event : nil
        }) {
            monitors.append(local)
        }
        menuBarTap = MouseDownTap(
            onDown: { [weak self] point, number in self?.tapPressed(at: point, press: number) },
            onUp: { [weak self] in self?.tapReleased() }
        )
        menuTracking = DistributedNotificationCenter.default().addObserver(
            forName: Self.menuTrackingBegan, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuBarClicked(at: NSEvent.mouseLocation, press: nil) }
        }
        keyWatch = PanelKeyWatch(facts: { [weak self] in
            guard let self, let panel = self.panel else {
                return PanelKeyLoss.Facts(panelOpen: false, panelIsKey: false, keyInApp: false, heldOpen: false, screen: .usage, mousePressed: false)
            }
            return PanelKeyLoss.Facts(
                panelOpen: self.isOpen, panelIsKey: panel.isKeyWindow, keyInApp: NSApp.keyWindow != nil,
                heldOpen: self.isHeldOpen, screen: self.navigation.screen, mousePressed: NSEvent.pressedMouseButtons != 0
            )
        }, onClose: { [weak self] in
            // A column press waiting for the item's action is this close's
            // press: that action must not open the panel again.
            guard let self else { return }
            self.closeOnMouseDown(press: self.press.columnPress)
        })
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let window = event.window
            let isEscape = event.keyCode == UsagePanel.escapeKey
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, isEscape, self.credits.owns(window) else { return false }
                self.closeCredits()
                return true
            }
            return handled ? nil : event
        }) {
            monitors.append(keys)
        }
    }

    /// Posted by every app as one of its menus starts tracking.
    private static let menuTrackingBegan = Notification.Name("com.apple.HIToolbox.beginMenuTrackingNotification")

    /// A mouse-down in this process: acts on it, and returns whether it goes
    /// on to what it landed on.
    func route(_ event: NSEvent, itemWindow: NSWindow?) -> Bool {
        let place: PanelClick
        if credits.owns(event.window) {
            place = .inPopover
        } else if event.window === panel {
            place = credits.landsOnOpenChip(event) ? .onOpenChip : .inPanel
        } else {
            place = event.window === itemWindow ? .onItem : .outside
        }
        switch place.outcome(popoverOpen: credits.isOpen) {
        case .deliver:
            // The item's own window: its action toggles, whatever the click map says.
            if place == .onItem, isOpen {
                _ = press.mouseDown(on: .onItem, seenBy: .eventMonitor, press: Self.quartzNumber(event))
            }
            return true
        case .closePopoverOnly:
            closeCredits()
            return false
        case .closePanel:
            mouseDownFromMonitor(event)
            return true
        }
    }

    /// A mouse-down an event monitor saw, placed by where it landed on
    /// screen: the item's window can sit on another screen's menu bar, and
    /// the system can draw the item outside this process.
    private func mouseDownFromMonitor(_ mouseDown: NSEvent) {
        guard isOpen else { return }
        // A global monitor's event has no window and carries screen coordinates.
        let point = mouseDown.window.map { $0.convertPoint(toScreen: mouseDown.locationInWindow) } ?? mouseDown.locationInWindow
        let number = Self.quartzNumber(mouseDown)
        guard press.mouseDown(on: clickMap().place(of: point), seenBy: .eventMonitor, press: number) else { return }
        closeOnMouseDown(press: number)
    }

    /// One observation at a time; it lapses while the panel is closed and
    /// `open` starts it again.
    private func observe() {
        guard !isObserving else { return }
        isObserving = true
        withObservationTracking {
            _ = state.snapshot
            _ = state.settings
            _ = state.launchAtLogin
            _ = state.updates
            _ = flow.sheet
            _ = flow.loginScreen
            _ = flow.running
            _ = flow.folderRefusal
        } onChange: { [weak self] in
            // Called as the change is about to land, so the page on the
            // window is still the one made before it. A fit before the task
            // below would make the screen again from the changed state: an
            // Account gone takes its buttons with it.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.pages.changeComing() }
            }
            Task { @MainActor in
                guard let self else { return }
                self.isObserving = false
                defer { self.pages.changeLanded() }
                guard self.isOpen else { return }
                let before = self.navigation
                self.navigate(byChange: true) { $0.follow(self.state.snapshot, running: self.flow.running) }
                // `navigate` draws only a move; anything else changed is drawn here.
                if self.navigation == before { self.layout() }
                self.observe()
            }
        }
    }
}


/// A listen-only Quartz event tap on the session's mouse-downs and -ups,
/// menu-bar clicks included. Listening to the mouse asks for no permission; where the
/// tap cannot be made, `init` fails and the caller goes without it.
@MainActor
final class MouseDownTap {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    /// The press's place in screen coordinates and its Quartz mouse event number.
    private let onDown: (CGPoint, Int64) -> Void
    private let onUp: () -> Void

    init?(onDown: @escaping (CGPoint, Int64) -> Void, onUp: @escaping () -> Void) {
        self.onDown = onDown
        self.onUp = onUp
        let kinds: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        // The tap holds this object unretained; `stop` must run before it goes.
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                if let info {
                    let tap = Unmanaged<MouseDownTap>.fromOpaque(info).takeUnretainedValue()
                    let location = event.location
                    let number = event.getIntegerValueField(.mouseEventNumber)
                    MainActor.assumeIsolated { tap.handle(type, at: location, press: number) }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return nil }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.port = port
        self.source = source
    }

    private func handle(_ type: CGEventType, at location: CGPoint, press number: Int64) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            onUp()
        default:
            // Quartz counts from the main screen's top left.
            let height = NSScreen.screens.first?.frame.height ?? 0
            onDown(PanelClickMap.screenPoint(fromDisplay: location, primaryHeight: height), number)
        }
    }

    func stop() {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil
        source = nil
    }
}
