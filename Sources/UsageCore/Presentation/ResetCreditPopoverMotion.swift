/// How the Reset Credit popover moves over its chip (spec 4.15 칩).
public enum ResetCreditPopoverMotion: Equatable, Sendable {
    /// The system popover's entrance, which grows out of its tail: the
    /// popover sits above the chip, so it grows upward from it.
    case growFromTail
    /// Fades in over `fadeDuration` without moving.
    case fadeOnly

    public enum Edge: Equatable, Sendable {
        case minY, maxY
    }

    public static func opening(reduceMotion: Bool) -> Self {
        reduceMotion ? .fadeOnly : .growFromTail
    }

    public static let fadeDuration: Double = 0.15

    /// A popover's animated resize keeps its content pinned to the top while
    /// the bubble grows, so the rows read after it opens would unroll
    /// downward. Unanimated, the bubble takes its new height at once, tail
    /// still on the chip, and only its top edge moves up.
    public static let animatesResize = false

    /// The most rows the popover keeps room for before the list is read.
    public static let reservedRowsCap = 6

    /// How many rows tall the popover is: the rows it holds, or, while it
    /// holds none ("불러오는 중…", "목록을 불러오지 못했어요"), as many as the
    /// chip counts (up to `reservedRowsCap`). It opens at the height the
    /// list will take, so the list coming in does not resize it.
    public static func rowSlots(rows: Int, count: Int?) -> Int {
        rows > 0 ? rows : min(max(count ?? 0, 0), reservedRowsCap)
    }

    public static func rowSlots(for line: PanelResetCredits) -> Int {
        rowSlots(rows: line.rows.count, count: line.count)
    }

    /// The height changes, in rows, as the popover goes through `lines`
    /// after it opens on the first: none while the list holds as many as the
    /// chip counted. A list longer than that grows it, and the tail keeps it
    /// on the chip, so it grows upward.
    public static func resizes(_ lines: [PanelResetCredits]) -> [Int] {
        let slots = lines.map(rowSlots(for:))
        return zip(slots, slots.dropFirst()).map { $1 - $0 }.filter { $0 != 0 }
    }

    /// The list is asked for once the opening has ended (the popover's
    /// `popoverDidShow`), or after this long at most: the engine's
    /// "불러오는 중…" and the rows redraw the panel, which would take frames
    /// from the opening.
    public static let readStartLimit: Double = 0.5

    /// The chip's top edge in the anchor view's own coordinates, which a
    /// flipped view counts from the top.
    public static func chipTopEdge(anchorIsFlipped: Bool) -> Edge {
        anchorIsFlipped ? .minY : .maxY
    }
}
