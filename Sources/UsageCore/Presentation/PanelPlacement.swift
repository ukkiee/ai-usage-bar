import CoreGraphics

/// Where the Usage Panel sits (spec 4.8 창, AC-14): centred under the Menu-Bar
/// Item, pushed back inside the screen at its edges, its top `gap` below the
/// item, and its bottom at least `bottomMargin` above the visible frame's
/// bottom.
///
/// The place is taken as the panel opens and kept while it stays open on the
/// same screen. The item's width follows its title (the share shown, a value
/// with more or fewer digits) and the system then moves the item sideways; an
/// open panel does not follow it, only its height changes under a fixed top
/// edge. When the screen it opened on goes away or its visible frame changes
/// so the panel would hang off it, the place is taken again under the item on
/// the screen it is on now. The next open takes a new place under the item
/// where it is then.
public struct PanelPlacement: Equatable, Sendable {
    /// Between the bottom of the item and the top of the panel.
    public static let gap: CGFloat = 6
    /// The panel is at most the screen's visible height less this, under an
    /// item at the top of the visible frame.
    public static let heightMargin: CGFloat = 12
    /// Between the panel's bottom, at its tallest, and the visible frame's
    /// bottom. The cap is the room under the panel's own top: a screen whose
    /// visible frame is its whole frame (a second display with no menu bar
    /// of its own) has the item's copy well below the visible top.
    public static let bottomMargin: CGFloat = heightMargin - gap

    public struct Spot: Equatable, Sendable {
        public var x: CGFloat
        public var top: CGFloat
        public var maxHeight: CGFloat

        /// Under `item` on the screen whose visible frame is `visible`.
        public init(width: CGFloat, item: CGRect, visible: CGRect) {
            x = min(max(item.midX - width / 2, visible.minX), visible.maxX - width)
            top = min(item.minY, visible.maxY) - PanelPlacement.gap
            maxHeight = Self.cap(top: top, visible: visible)
        }

        static func cap(top: CGFloat, visible: CGRect) -> CGFloat {
            top - visible.minY - PanelPlacement.bottomMargin
        }

        /// The panel's frame at `height`, capped, hanging from the top edge.
        public func frame(width: CGFloat, height: CGFloat) -> CGRect {
            let height = min(height, maxHeight)
            return CGRect(x: x, y: top - height, width: width, height: height)
        }

        /// The spot `width` wide still lies inside `visible`; its cap then
        /// is what `visible` leaves under its top, growing back as the Dock
        /// goes.
        func kept(width: CGFloat, inside visible: CGRect) -> Spot? {
            guard x >= visible.minX - 0.5, x + width <= visible.maxX + 0.5,
                  top <= visible.maxY + 0.5, top > visible.minY else { return nil }
            var spot = self
            spot.maxHeight = Self.cap(top: top, visible: visible)
            return spot
        }
    }

    public private(set) var spot: Spot?
    /// The visible frame `spot` was last checked against.
    private var visible: CGRect?

    public init() {}

    /// The panel opens: its next spot is taken under the item again.
    public mutating func reopen() {
        spot = nil
        visible = nil
    }

    /// The spot taken since the last `reopen`, while the screen the item is
    /// on keeps the visible frame it had; or one under the item `where`
    /// gives, the first time and whenever that screen's visible frame changed
    /// so the spot no longer lies inside it. Nil while the item is nowhere
    /// (off its window while displays change) and no spot was taken; the next
    /// call then tries again.
    public mutating func spot(width: CGFloat, under where: () -> (item: CGRect, visible: CGRect)?) -> Spot? {
        guard let found = `where`() else { return spot }
        if let spot, found.visible == visible { return spot }
        let next = spot?.kept(width: width, inside: found.visible)
            ?? Spot(width: width, item: found.item, visible: found.visible)
        spot = next
        visible = found.visible
        return next
    }

    /// The item and the visible frame of the screen under it, as the panel
    /// opening from `click` should hang. The item's window reports one
    /// screen (`itemScreen`), but the system draws the item in every
    /// screen's menu bar; a click on another screen's copy opens the panel
    /// there, under that copy as a whole, wherever in it the click landed.
    /// That copy is where `seen` last saw the item on that screen, with the
    /// item's width now and the right edge it had there. Never seen there, it
    /// is taken at the same distance from that screen's right and top edges,
    /// which holds only while both menu bars hold the same items to its right.
    /// A click on no screen (or none at all) leaves the item where its window
    /// has it.
    public static func itemPlace(
        item: CGRect,
        itemScreen: (frame: CGRect, visible: CGRect),
        screens: [(frame: CGRect, visible: CGRect)],
        click: CGPoint?,
        seen: ItemSightings = ItemSightings()
    ) -> (item: CGRect, visible: CGRect) {
        guard let click, !holds(itemScreen.frame, click),
              let clicked = screens.first(where: { holds($0.frame, click) }) else {
            return (item, itemScreen.visible)
        }
        if let last = seen.lastSeen(onScreen: clicked.frame) {
            // A status item keeps its right edge as its title changes width.
            return (CGRect(x: last.maxX - item.width, y: last.minY, width: item.width, height: item.height), clicked.visible)
        }
        let copy = item.offsetBy(dx: clicked.frame.maxX - itemScreen.frame.maxX, dy: clicked.frame.maxY - itemScreen.frame.maxY)
        return (copy, clicked.visible)
    }

    /// Where the item's window was last seen on each screen, by the screen's
    /// frame. The window sits in one screen's menu bar at a time and moves to
    /// another's as that one becomes active; the menu bars can hold different
    /// items, so the item is not at the same place on every screen.
    public struct ItemSightings: Equatable, Sendable {
        private struct Sighting: Equatable, Sendable {
            var screen: CGRect
            var item: CGRect
        }

        private var sightings: [Sighting] = []

        public init() {}

        public mutating func saw(_ item: CGRect, onScreen screen: CGRect) {
            sightings.removeAll { $0.screen == screen }
            sightings.append(Sighting(screen: screen, item: item))
        }

        public func lastSeen(onScreen screen: CGRect) -> CGRect? {
            sightings.last { $0.screen == screen }?.item
        }
    }

    /// The top edge counts, as in `PanelClickMap`: a click pushed to the top
    /// of a screen reports the frame's maxY, which `CGRect.contains` leaves out.
    private static func holds(_ frame: CGRect, _ point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x < frame.maxX && point.y >= frame.minY && point.y <= frame.maxY
    }
}
