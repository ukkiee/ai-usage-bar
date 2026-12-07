import CoreGraphics

/// The places a mouse-down can land while the Usage Panel is open, in screen
/// coordinates (origin at the main screen's bottom left, y up). It sorts the
/// clicks no window of this app receives: other apps', and the menu bar's,
/// which the system tracks itself and never hands to an event monitor.
public struct PanelClickMap: Equatable, Sendable {
    public var popover: CGRect?
    public var panel: CGRect?
    /// Every place the Menu-Bar Item is drawn (`itemAreas`).
    public var items: [CGRect]
    /// Every screen's menu bar (`menuBars`).
    public var menuBars: [CGRect]

    public init(popover: CGRect?, panel: CGRect?, items: [CGRect], menuBars: [CGRect]) {
        self.popover = popover
        self.panel = panel
        self.items = items
        self.menuBars = menuBars
    }

    /// The popover can reach over the menu bar, so it and the panel come
    /// before the item and the bar. The item takes its whole column of the
    /// menu bar it sits in, the strips above and below it and the screen's
    /// top row included: the system hands a press there to the item, whose
    /// own action then toggles the panel. Closing such a press on its
    /// mouse-down as well would leave that action to open the panel again.
    /// A press just left or right of the column is one on the menu bar.
    public func place(of point: CGPoint) -> PanelClick {
        if let popover, Self.holds(popover, point) { return .inPopover }
        if let panel, Self.holds(panel, point) { return .inPanel }
        if itemColumns.contains(where: { Self.holds($0, point) }) { return .onItem }
        if menuBars.contains(where: { Self.holds($0, point) }) { return .onMenuBar }
        return .outside
    }

    /// Each place the item is drawn, stretched to the full height of the menu
    /// bar it overlaps; an item on no menu bar is its frame alone.
    var itemColumns: [CGRect] {
        items.map { item in
            guard let bar = menuBars.first(where: { $0.intersects(item) }) else { return item }
            let bottom = min(item.minY, bar.minY)
            return CGRect(x: item.minX, y: bottom, width: item.width, height: max(item.maxY, bar.maxY) - bottom)
        }
    }

    /// Where the item is on screen: its own frame, and the same place in every
    /// other screen's menu bar, where the system draws it too (menu-bar items
    /// keep their distance from the screen's right edge on every display).
    public static func itemAreas(item: CGRect, itemScreen: CGRect?, screens: [CGRect]) -> [CGRect] {
        guard let home = itemScreen else { return [item] }
        return [item] + screens.filter { $0 != home }.map {
            item.offsetBy(dx: $0.maxX - home.maxX, dy: $0.maxY - home.maxY)
        }
    }

    /// Each screen's menu bar: the band above its visible frame, never thinner
    /// than `thickness` nor than the tallest such band on any screen. A
    /// screen can report its visible frame as the whole screen while the
    /// system still draws a full menu bar on it, as tall as the main
    /// screen's; and a menu bar that hides itself still takes a click on
    /// the screen's top row.
    public static func menuBars(screens: [(frame: CGRect, visible: CGRect)], thickness: CGFloat) -> [CGRect] {
        let tallest = screens.map { $0.frame.maxY - $0.visible.maxY }.max() ?? 0
        return screens.map { screen in
            let height = max(screen.frame.maxY - screen.visible.maxY, tallest, thickness)
            return CGRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height)
        }
    }

    /// A Quartz event's location (origin at the main screen's top left, y
    /// down) in screen coordinates.
    public static func screenPoint(fromDisplay point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// Whether a click at `point` takes the open popover's chip, all in the
    /// chip view's own coordinates: only on the capsule drawn and pressed
    /// (`chipPath`), and only where the panel's scroll area leaves the chip
    /// in sight (`visible`). A click in a corner off the capsule or on a part
    /// scrolled out of sight lands on the panel instead.
    public static func chipTakes(_ point: CGPoint, bounds: CGRect, visible: CGRect) -> Bool {
        visible.contains(point) && chipPath(in: bounds).contains(point)
    }

    /// The chip's capsule in `bounds`: its height rounds both ends. The chip
    /// is drawn and pressed on this path, so a click is judged on the very
    /// shape on screen; SwiftUI's own `Capsule` rounds its ends on a
    /// slightly different curve.
    public static func chipPath(in bounds: CGRect) -> CGPath {
        let radius = min(bounds.width, bounds.height) / 2
        return CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// The top edge counts: a pointer pushed to the top of a screen reports
    /// the frame's maxY, which `CGRect.contains` leaves out.
    private static func holds(_ rect: CGRect, _ point: CGPoint) -> Bool {
        point.x >= rect.minX && point.x < rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }
}
