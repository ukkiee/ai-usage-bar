/// One mouse press reaches the Usage Panel along several paths: the session
/// tap sees its mouse-down and mouse-up, the event monitors its mouse-down,
/// and the Menu-Bar Item's action fires on its mouse-up.
///
/// A press in the item's column of the menu bar (`PanelClick.onItem`) is left
/// to the item's action, which the system sends for the strips above and
/// below the item as well. Should that action not come within `grace` of the
/// release (a screen where the system keeps the press to itself), the press
/// lapses and the panel closes all the same.
///
/// A press elsewhere on the menu bar closes the panel on its mouse-down.
/// Remembering that press keeps its action, should the system hand it to the
/// item too, from opening the panel again. Presses are told apart by Quartz's
/// mouse event number, which a mouse-down and its mouse-up share; a number of
/// 0 or less is none. An action with no mouse press behind it (VoiceOver,
/// keyboard) toggles as usual.
public struct PanelPress: Equatable, Sendable {
    /// How long after a column press's release its item action may still
    /// come; the action follows the mouse-up straight away.
    public static let grace: Double = 0.4

    private var closer: Int64?
    private var column: Column?

    private struct Column: Equatable, Sendable {
        var press: Int64?
        var releasedAt: Double?
    }

    public init() {}

    public enum ItemAction: Equatable, Sendable {
        case open
        case close
        /// The press already closed the panel on its mouse-down.
        case none
    }

    public enum Lapse: Equatable, Sendable {
        /// The item's action came, or the press is not released yet, or the
        /// wait is not over.
        case keep
        /// No action came for the press: close the panel, and remember the
        /// press as its closer should its action still turn up.
        case close(press: Int64?)
    }

    /// The column press still waiting for the item's action, if any. A close
    /// with no mouse-down of its own (the keys leaving the app) remembers it
    /// through `closed(by:)`, so that action does not open the panel again.
    public var columnPress: Int64? { column?.press }

    /// A mouse-down closed the panel.
    public mutating func closed(by press: Int64?) {
        closer = Self.known(press)
    }

    /// A mouse-down landed on the item or its column while the panel is open.
    /// The session tap and an event monitor can both see one press, the
    /// monitor possibly after the tap's mouse-up: the same press again keeps
    /// its release.
    public mutating func pressedItem(_ press: Int64?) {
        let press = Self.known(press)
        if let press, column?.press == press { return }
        column = Column(press: press, releasedAt: nil)
    }

    /// The paths that see a mouse-down while the panel is open.
    public enum Watcher: Equatable, Sendable {
        /// Sees every press, menu bars included, but judges only those on a
        /// menu bar; where it is not made, the monitors alone see the press.
        case sessionTap
        /// This process's own and other apps' mouse-downs; none on a menu bar.
        case eventMonitor
    }

    /// A mouse-down while the panel is open, as one path saw it. A press in
    /// the item's column is remembered for the item's action whichever path
    /// saw it, so a close with no mouse-down of its own (the keys leaving the
    /// app) still knows it. Returns whether the press closes the panel now.
    public mutating func mouseDown(on place: PanelClick, seenBy watcher: Watcher, press: Int64?) -> Bool {
        switch place {
        case .onItem:
            pressedItem(press)
            return false
        case .onMenuBar:
            return true
        case .inPopover, .onOpenChip, .inPanel, .outside:
            return watcher == .eventMonitor
        }
    }

    /// A mouse button came up at `time` (seconds, any steady clock). Returns
    /// when to call `lapse`, or nil when no column press is waiting.
    public mutating func released(at time: Double) -> Double? {
        guard column != nil, column?.releasedAt == nil else { return nil }
        column?.releasedAt = time
        return time + Self.grace
    }

    public mutating func lapse(at now: Double) -> Lapse {
        guard let column, let released = column.releasedAt, now >= released + Self.grace else { return .keep }
        self.column = nil
        return .close(press: column.press)
    }

    /// The item's action, for the press behind it.
    public mutating func itemAction(press: Int64?, panelOpen: Bool) -> ItemAction {
        let closedItsPanel = Self.known(press).map { $0 == closer } ?? false
        closer = nil
        column = nil
        if closedItsPanel { return .none }
        return panelOpen ? .close : .open
    }

    private static func known(_ press: Int64?) -> Int64? {
        guard let press, press > 0 else { return nil }
        return press
    }
}
