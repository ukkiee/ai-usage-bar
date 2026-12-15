/// Why a login the panel's screens started came to an end, the X aside
/// (spec 4.10). The X is pressed on the open panel, and a press that leaves
/// the name screen ends no login, so neither is told here.
public enum PanelLoginEnd: Equatable, Sendable {
    /// The login was found; its screens go.
    case loggedIn
    /// The CLI ended without a login, timed out or was not found: the login
    /// screen shows why.
    case failed

    /// Where the panel opens to show this end, or nil when it stays as it
    /// is. A closed panel (one fading out included) opens on the result: for
    /// a login, the screen the login goes back to (`PanelNavigation.loginClosed`);
    /// for a failure, the login screen with it, its way back as if walked
    /// there. An open panel is the user's: the end neither moves it here nor
    /// closes it, wherever the keys are. With the item's place unread
    /// (`itemPlaced` false: displays changing) nothing opens, as the panel
    /// can only be fitted to the result screen under the item.
    public func opening(_ login: PanelLogin, from navigation: PanelNavigation, panelOpen: Bool, itemPlaced: Bool) -> PanelNavigation? {
        guard !panelOpen, itemPlaced else { return nil }
        var next = navigation
        next.reopen(running: login)
        if self == .loggedIn { next.loginClosed(login) }
        return next
    }
}
