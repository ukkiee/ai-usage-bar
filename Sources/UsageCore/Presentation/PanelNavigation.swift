import Foundation

/// One screen of the Usage Panel. The usage screen is the first;
/// the others slide in from the right over it.
public enum PanelScreen: Hashable, Sendable {
    case usage
    case settings
    /// One Account's screen, by Account id.
    case account(String)
    /// Add Account: the service list, and adding a folder that already holds a login.
    case addAccount
    /// Add Account's name screen for one service.
    case newAccountName(Provider)
    /// A new Account's login screen, once its login started.
    case newAccountLogin
    /// "Sign In Again" of one Account, by id: a login screen too.
    case relogin(String)

    /// Login screens have no header, only an X that stops the login.
    public var isLogin: Bool {
        switch self {
        case .newAccountLogin, .relogin: true
        default: false
        }
    }

    /// The screens of Add Account, which all go when its login is done.
    var isAddingAccount: Bool {
        switch self {
        case .addAccount, .newAccountName, .newAccountLogin: true
        default: false
        }
    }
}

/// A login the panel's screens started. Its owner keeps it running while the
/// panel is closed, so the screens only learn whether one runs.
public enum PanelLogin: Hashable, Sendable {
    case newAccount
    case relogin(String)

    /// The screen that shows this login.
    public var screen: PanelScreen {
        switch self {
        case .newAccount: .newAccountLogin
        case .relogin(let id): .relogin(id)
        }
    }
}

/// Which screen the Usage Panel shows and the way back from it. The panel
/// keeps one for as long as the app runs; `reopen` decides where a new
/// opening starts.
public struct PanelNavigation: Equatable, Sendable {
    /// From the usage screen to the screen shown. Never empty.
    public private(set) var path: [PanelScreen] = [.usage] {
        // A card lives only as long as the screen it is drawn on is shown:
        // any move off it (‹, ⌘,, the card's OK, a login screen on top, the
        // next opening's `reopen`) loses the card, so both records go. A
        // later screen of the same id is drawn afresh, without the card.
        didSet {
            if let id = removalOnScreen, screen != .account(id) { removalOnScreen = nil }
            if let held = heldRemoval, screen != .account(held) { heldRemoval = nil }
        }
    }
    /// The Account whose removal was started from the card of the screen
    /// shown, while that screen stays shown and the removal runs. Only that
    /// screen has a card to show how the removal ended.
    public private(set) var removalOnScreen: String?
    /// The Account screen kept on after its removal forgot the Account
    /// because its card still has something to say
    /// (`RemovalResult.holdsAccountScreen`): the
    /// discovery that no longer lists the Account leaves it up until the user
    /// closes the card.
    public private(set) var heldRemoval: String?
    /// The last move went deeper: the new screen slides in from the right.
    /// False after a move back, when the old screen leaves to the right.
    public private(set) var isForward = true
    /// Where a "Sign In Again" went back to: the way to the screen it was started
    /// from, kept from its start to its end however its screen is reached
    /// meanwhile. A new Account's login always goes back to settings.
    private var reloginOrigin: ReloginOrigin?

    private struct ReloginOrigin: Equatable, Sendable {
        var id: String
        var path: [PanelScreen]
    }

    public init() {}

    public var screen: PanelScreen { path.last ?? .usage }

    /// "Remove" (or "Remove Without Signing Out") was pressed on the card of `id`'s
    /// screen.
    public mutating func removalStarted(_ id: String) {
        guard screen == .account(id) else { return }
        removalOnScreen = id
    }

    /// A removal of `id` ended. Its screen is held only when the result
    /// asks for it and the card it was started from is still in sight: a
    /// closed panel shows no card, and a screen moved
    /// away from, or opened again since, has none. Without its card the
    /// screen would leave the forgotten Account's fields on, so the list
    /// takes it as it takes every other gone Account.
    public mutating func removalEnded(_ id: String, _ result: RemovalResult, panelOpen: Bool) {
        guard removalOnScreen == id else { return }
        removalOnScreen = nil
        guard panelOpen, result.holdsAccountScreen else { return }
        heldRemoval = id
    }

    /// The card a removal ended on was closed ("OK", Return, Esc): the
    /// settings screen, the one the Account screen was opened from.
    public mutating func closeRemovalEnding(_ id: String) {
        guard screen == .account(id) else { return }
        isForward = false
        path = Array(path.prefix { $0 != .account(id) })
        if path.isEmpty { path = [.usage, .settings] }
    }

    /// "‹ Back" is there on every screen but the usage screen.
    public var canGoBack: Bool { path.count > 1 }

    /// Every opening starts on the usage screen, unless a login the screens
    /// started still runs: then on that login's screen, its way back as if
    /// the user had walked there.
    public mutating func reopen(running login: PanelLogin?) {
        isForward = true
        switch login {
        case nil: path = [.usage]
        case .newAccount: path = [.usage, .settings, .newAccountLogin]
        case .relogin(let id): path = origin(of: id) + [.relogin(id)]
        }
    }

    private func origin(of id: String) -> [PanelScreen] {
        guard let reloginOrigin, reloginOrigin.id == id, !reloginOrigin.path.isEmpty else { return [.usage] }
        return reloginOrigin.path
    }

    /// The gear, ⌘, and "Open Settings": the settings screen, from wherever the
    /// panel is.
    public mutating func openSettings() {
        guard screen != .settings else { return }
        isForward = !path.contains(.settings)
        path = [.usage, .settings]
    }

    /// A deeper screen. One already on the way back is gone back to instead.
    public mutating func show(_ next: PanelScreen) {
        if let index = path.firstIndex(of: next) {
            isForward = false
            path = Array(path.prefix(through: index))
        } else {
            isForward = true
            path.append(next)
        }
    }

    public mutating func back() {
        guard canGoBack else { return }
        isForward = false
        path.removeLast()
    }

    /// Asks to show `wanted`'s screen while `running` may hold the one login
    /// the app runs at a time. Returns whether to start a fresh form or login
    /// for `wanted`: false when a login runs, whose screen is shown instead.
    public mutating func startLogin(_ wanted: PanelLogin, running: PanelLogin?) -> Bool {
        if running == nil, case .relogin(let id) = wanted {
            reloginOrigin = ReloginOrigin(id: id, path: Array(path.prefix { $0 != wanted.screen }))
        }
        show(running?.screen ?? wanted.screen)
        return running == nil
    }

    /// "Add Account": its service list, or the screen of the login that runs.
    /// Returns whether to start afresh: false when a login runs.
    public mutating func openAddAccount(running: PanelLogin?) -> Bool {
        show(running?.screen ?? .addAccount)
        return running == nil
    }

    /// A login's CLI started: its login screen, unless already there.
    public mutating func loginStarted(_ login: PanelLogin) {
        guard screen != login.screen else { return }
        show(login.screen)
    }

    /// A login's screen has nothing more to show once its login is done and
    /// its owner dropped it: the panel goes back from it. A new Account's
    /// takes Add Account's other screens with it, back to the settings screen.
    /// The login's screen, when shown, goes back to where its login began: the
    /// settings screen for a new Account, the screen "Sign In Again" was pressed
    /// on for that. Shown elsewhere, the panel stays where it is.
    public mutating func loginClosed(_ login: PanelLogin) {
        var origin: [PanelScreen]?
        switch login {
        case .newAccount:
            origin = [.usage, .settings]
        case .relogin(let id):
            if let kept = reloginOrigin, kept.id == id {
                origin = kept.path
                reloginOrigin = nil
            }
        }
        let gone: (PanelScreen) -> Bool = { login == .newAccount ? $0.isAddingAccount : $0 == login.screen }
        guard path.contains(where: gone) else { return }
        if gone(screen) {
            isForward = false
            if let origin { path = origin }
        }
        path.removeAll(where: gone)
        if path.isEmpty { path = [.usage] }
    }

    /// What a snapshot leaves of the screens: an Account screen (or a
    /// "Sign In Again" screen with no login running) whose Account the list no
    /// longer holds goes, back to the screen before it, the settings screen.
    /// Nothing goes while the first discovery runs: the list is not known yet.
    public mutating func follow(_ snapshot: Snapshot, running: PanelLogin?) {
        guard !snapshot.isFindingAccounts else { return }
        keepAccounts(Set(snapshot.accounts.map(\.id)), running: running)
    }

    /// An Account screen whose Account left the list (taken off it, or its
    /// folder gone) goes. The screen of the login `running` stays until that
    /// login ends, so its progress and Cancel stay in reach; the gone screens on
    /// its way back go.
    public mutating func keepAccounts(_ ids: Set<String>, running: PanelLogin?) {
        let held = heldRemoval
        let gone: (PanelScreen) -> Bool = { screen in
            guard screen != running?.screen else { return false }
            if let held, screen == .account(held) { return false }
            switch screen {
            case .account(let id), .relogin(let id): return !ids.contains(id)
            default: return false
            }
        }
        if var kept = reloginOrigin {
            kept.path = Array(kept.path.prefix { !gone($0) })
            reloginOrigin = kept
        }
        guard path.contains(where: gone) else { return }
        isForward = false
        if let login = running?.screen, path.contains(login) {
            path.removeAll(where: gone)
        } else {
            path = Array(path.prefix { !gone($0) })
        }
    }
}

extension RemovalResult {
    /// The Account is forgotten, so the next discovery no longer lists it,
    /// yet the card has a line to show: its screen and card stay until the
    /// user closes the card, whose one button is "OK".
    public var holdsAccountScreen: Bool { forgetsAccount && failureText != nil }
}
