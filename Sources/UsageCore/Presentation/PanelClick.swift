/// Where a mouse-down lands while the Usage Panel is open, and what it does
/// (spec 4.8 닫기, 4.15 "한도 재설정" chip, AC-14, AC-39). A Reset Credit
/// popover is a window of its own, so a click in it counts as one in the panel.
public enum PanelClick: Equatable, Sendable {
    case inPopover
    /// The chip whose popover is up: the chip's own press closes it.
    case onOpenChip
    /// Anywhere else in the panel, its buttons and other chips included.
    case inPanel
    /// The Menu-Bar Item and its column of the menu bar (the strips above and
    /// below it, the screen's top row over it), whose own action toggles the
    /// panel on mouse-up.
    case onItem
    /// Any menu bar off the item's column: its empty space, the screen's top
    /// row elsewhere, another app's menu titles, other menu-bar items.
    case onMenuBar
    case outside

    public enum Outcome: Equatable, Sendable {
        /// The click reaches what is under it.
        case deliver
        /// The popover closes and the click goes no further: the first click
        /// off an open popover must not also press the button under it.
        case closePopoverOnly
        /// The panel closes, its popover with it.
        case closePanel
    }

    public func outcome(popoverOpen: Bool) -> Outcome {
        switch self {
        case .inPopover, .onOpenChip, .onItem: .deliver
        case .inPanel: popoverOpen ? .closePopoverOnly : .deliver
        case .onMenuBar, .outside: .closePanel
        }
    }
}
