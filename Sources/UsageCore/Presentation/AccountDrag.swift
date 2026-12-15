import Foundation

/// One drag of an Account row by its ≡ handle in the settings screen's list,
/// from the lift to the release or cancel. The row is drawn as a card lifted
/// over the list that follows the pointer (`cardTop`), and the other rows
/// are drawn in `shown`, stepping aside to leave a gap at `gapIndex`.
/// Nothing is saved until `release(onList: true, save:)`, and a drag that
/// ends any other way leaves the order alone. When the list changes under
/// the drag, `relist(_:layout:)` carries it onto the rows as listed now.
public struct AccountDrag: Equatable, Sendable {
    /// The list's rows: all one height, a fixed gap between them.
    public struct Layout: Equatable, Sendable {
        public var rowHeight: Double
        public var spacing: Double

        public init(rowHeight: Double, spacing: Double) {
            self.rowHeight = rowHeight
            self.spacing = spacing
        }

        /// From one row's top to the next.
        public var pitch: Double { rowHeight + spacing }

        /// Whether a pointer at `x`, `y` (from the first row's top-left) is
        /// on a list of `rows` rows `width` wide, counting `margin` above
        /// the first row and below the last.
        public func contains(x: Double, y: Double, width: Double, rows: Int, margin: Double) -> Bool {
            let height = Double(rows) * pitch - spacing
            return x >= 0 && x <= width && y >= -margin && y <= height + margin
        }
    }

    /// The ids as listed when the drag began, or when the list last changed
    /// under it: what the rows go back to and what a drop's offsets count.
    public private(set) var original: [String]
    /// The dragged row's id.
    public let dragged: String
    /// How far below the dragged row's top the pointer took hold of it, so
    /// the card does not jump to put its top under the pointer.
    public let grab: Double
    /// The order with the dragged row where the pointer would drop it.
    private var order: [String]
    private var isOverList = false
    /// The pointer's last height, on the list or off it.
    private var pointerY: Double?
    /// Let go or cancelled: the order is final and the card goes to the gap.
    public private(set) var isReleased = false

    /// Nil when `id` is not listed.
    public init?(ids: [String], dragging id: String) {
        guard ids.contains(id) else { return nil }
        original = ids
        dragged = id
        order = ids
        grab = 0
    }

    /// Lifted by a pointer at `y`, measured down from the top of the first row.
    public init?(ids: [String], dragging id: String, liftedAt y: Double, layout: Layout) {
        guard let index = ids.firstIndex(of: id) else { return nil }
        original = ids
        dragged = id
        order = ids
        grab = y - Double(index) * layout.pitch
        pointerY = y
    }

    /// The order to draw: where a drop would leave the rows, or the first
    /// order while the pointer is off the list.
    public var shown: [String] { isOverList ? order : original }

    /// Where the dragged row's gap is in `shown`: its own place while the
    /// pointer is off the list.
    public var gapIndex: Int { shown.firstIndex(of: dragged) ?? 0 }

    /// Where the card's top is drawn, measured like the pointer: under the
    /// pointer as it was grabbed, kept within the list and its `margin`, and
    /// on the gap once released.
    public func cardTop(layout: Layout, margin: Double) -> Double {
        let gap = Double(gapIndex) * layout.pitch
        guard !isReleased, let pointerY else { return gap }
        let lowest = Double(max(original.count - 1, 0)) * layout.pitch + margin
        return min(max(pointerY - grab, -margin), lowest)
    }

    /// The pointer moved to `y`, on the list or off it. Off it the card
    /// still follows, and the rows go back to the first order.
    public mutating func move(to y: Double, onList: Bool, layout: Layout) {
        guard y.isFinite else { return }
        pointerY = y
        pointer(at: onList ? y : nil, layout: layout)
    }

    /// The pointer moved to `y`, measured down from the top of the first row
    /// as `shown` lays out, or left the list (nil). Over a row's upper half
    /// the gap goes before that row, over its lower half after it; a gap
    /// between rows counts as the lower half of the row above it, and anything
    /// above the first row or below the last as the top or the bottom. Over
    /// the dragged row's own gap nothing moves, so a row that just stepped
    /// aside does not swap straight back.
    public mutating func pointer(at y: Double?, layout: Layout) {
        guard !isReleased else { return }
        guard let y, y.isFinite else {
            order = original
            isOverList = false
            return
        }
        isOverList = true
        guard let from = order.firstIndex(of: dragged) else { return }
        let pitch = layout.pitch
        let row = min(max(Int((y / max(pitch, 1)).rounded(.down)), 0), order.count - 1)
        guard row != from else { return }
        let lower = y - Double(row) * pitch >= layout.rowHeight / 2
        var rest = order
        rest.remove(at: from)
        let target = row < from ? row : row - 1
        rest.insert(dragged, at: lower ? target + 1 : target)
        order = rest
    }

    /// The list changed under the drag (a refresh found an Account, or one
    /// was hidden or removed). The drag goes on over `ids`: the gap is where
    /// the pointer's last height falls on them, the card stays under the
    /// pointer, and a drop saves offsets over `ids`, so what is drawn and
    /// what is saved are one order of the rows as listed now. If the dragged
    /// row is not among `ids` the drag is cancelled and nothing is saved.
    /// The same ids again change nothing, so a row that stepped aside stays.
    public mutating func relist(_ ids: [String], layout: Layout) {
        guard !isReleased, ids != original else { return }
        guard ids.contains(dragged) else {
            cancel()
            return
        }
        let wasOverList = isOverList
        original = ids
        order = ids
        isOverList = false
        if wasOverList, let pointerY { pointer(at: pointerY, layout: layout) }
    }

    /// The mouse button came up. On the list the order is saved (`drop`);
    /// off it the first order comes back. Either way the drag is over, and a
    /// second release saves nothing.
    public mutating func release(onList: Bool, save: ([String], IndexSet, Int) -> Void) {
        guard !isReleased else { return }
        if onList {
            drop(save: save)
        } else {
            order = original
        }
        isReleased = true
    }

    /// The drag ended without a release on the list (the gesture was cut off):
    /// the first order, nothing saved.
    public mutating func cancel() {
        release(onList: false) { _, _, _ in }
    }

    /// The drop on the list: `save` gets the move, with `List.onMove`'s
    /// offsets over `original`, once when the order changed and never when
    /// the row lands in its own place or the pointer is off the list.
    public func drop(save: ([String], IndexSet, Int) -> Void) {
        guard order != original,
              let from = original.firstIndex(of: dragged),
              let to = order.firstIndex(of: dragged) else { return }
        save(original, IndexSet(integer: from), to > from ? to + 1 : to)
    }
}
