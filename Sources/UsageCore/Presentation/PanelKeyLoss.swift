import Foundation

/// What the Usage Panel does once a window of this app stopped being key
/// (spec 4.8 닫기). The panel borrows the keys from the frontmost app without
/// bringing this app forward, and that app can take them back with no click
/// anywhere: the panel would stay up taking no keys, Esc included. So keys
/// that left the app close it the way an outside click does. Keys that went to
/// another window of the app (a popover, an alert) keep it, as do the folder
/// picker holding it open and a login screen, whose own "브라우저 열기" sends
/// the keys to the browser while its code and progress must stay in sight.
/// A login screen going does not judge the keys again: a panel open as its
/// login ends stays open, and closes on the next outside click or resign.
/// The login screen's exception is the screen the keys moved on, not the one
/// shown when the judgement runs: a resign on the login screen judged after
/// the login ended (the next turn, a press's grace) keeps the panel.
public enum PanelKeyLoss: Equatable, Sendable {
    case close
    case keepOpen
    /// A mouse press is under way: the click's own paths (outside click,
    /// the item's toggle, a click in the panel making it key again) act on
    /// it first, and the keys are judged again once it is released.
    case afterPress
    /// The panel is not up, or is key again.
    case none

    public struct Facts: Sendable {
        /// Shown and not fading out.
        public var panelOpen: Bool
        public var panelIsKey: Bool
        /// Some window of this app is key.
        public var keyInApp: Bool
        public var heldOpen: Bool
        public var screen: PanelScreen
        public var mousePressed: Bool

        public init(panelOpen: Bool, panelIsKey: Bool, keyInApp: Bool, heldOpen: Bool, screen: PanelScreen, mousePressed: Bool) {
            self.panelOpen = panelOpen
            self.panelIsKey = panelIsKey
            self.keyInApp = keyInApp
            self.heldOpen = heldOpen
            self.screen = screen
            self.mousePressed = mousePressed
        }
    }

    public static func outcome(_ facts: Facts) -> PanelKeyLoss {
        guard facts.panelOpen, !facts.panelIsKey else { return .none }
        if facts.keyInApp || facts.heldOpen || facts.screen.isLogin { return .keepOpen }
        return facts.mousePressed ? .afterPress : .close
    }
}
