import Foundation

/// The Account block's two columns. The left one holds the logo
/// and, under it, each Window row's name; the right one starts the name, the
/// email and every bar at one x. That x is shared by every block shown, so the
/// widest logo or Window name of any Account sets it for all.
public enum AccountHeadGrid {
    /// Between the left column and the right one, in the head and in every
    /// Window row, and between a row's other parts.
    public static let gap: Double = 10
    /// The least room between a row's percent and its reset text, on top of
    /// the gaps either side.
    public static let resetSpacer: Double = 8
    /// The bar never gets shorter than this, whatever else takes the row.
    public static let shortestTrack: Double = 40
    /// The widest Window name the left column grows for: the common names
    /// (the Korean 5-hour and Weekly names 30 and 22, Fable 32, Opus 31,
    /// Sonnet 42 points at 12.5 points)
    /// with a little slack for font differences. A longer name ("GPT-5.3-Codex-Spark", 132) would push every
    /// block's name and bars toward the panel's middle, so it gets a line of
    /// its own instead (`hasOwnLine`).
    public static let commonNameLimit: Double = 48

    /// What one block brings to the left column: its logo's width (0 without
    /// a logo) and the width of each of its Window names.
    public struct Block: Equatable, Sendable {
        public var logo: Double
        public var windowNames: [Double]

        public init(logo: Double, windowNames: [Double]) {
            self.logo = logo
            self.windowNames = windowNames
        }
    }

    /// How much smaller than the name and email lines together the logo is
    /// when both lines show: a logo the full height of both outweighs the name
    /// beside it.
    public static let emailLogoInset: Double = 4

    /// The logo is a square `emailLogoInset` short of the name and email lines
    /// together (about 28 points), or as tall as the name line alone when no
    /// email shows; `nameEmailSpacing` is the room the head leaves between the
    /// two lines.
    public static func logoSide(nameLine: Double, emailLine: Double?, nameEmailSpacing: Double = 3) -> Double {
        guard let emailLine else { return nameLine }
        return nameLine + nameEmailSpacing + emailLine - emailLogoInset
    }

    /// The widest logo of every block, or the widest Window name of every
    /// block that is at most `commonNameLimit` and `limit` (which keeps the
    /// bars at `shortestTrack`), whichever is wider. Longer names do not
    /// count: they go on their own line. A logo always fits whole, past the
    /// limit if it must.
    public static func leftColumn<Blocks: Sequence>(_ blocks: Blocks, limit: Double) -> Double where Blocks.Element == Block {
        let cap = min(commonNameLimit, limit)
        var logo = 0.0
        var name = 0.0
        for block in blocks {
            logo = max(logo, block.logo)
            for width in block.windowNames where width <= cap {
                name = max(name, width)
            }
        }
        return max(logo, name)
    }

    /// A Window name wider than the left column sits on its own line just
    /// above its row, from the column's left edge, and leaves the row's name
    /// cell empty.
    public static func hasOwnLine(nameWidth: Double, leftColumn: Double) -> Bool {
        nameWidth > leftColumn
    }

    /// Where the name, the email and the bars start.
    public static func rightColumnStart(leftColumn: Double) -> Double {
        leftColumn + gap
    }

    /// The widest left column a Window row of `rowWidth` can give with its
    /// percent and reset columns whole and its bar at `shortestTrack`. A row
    /// is the name, bar, percent, spacer and reset text, four gaps apart.
    public static func leftColumnLimit(rowWidth: Double, percentColumn: Double, resetColumn: Double) -> Double {
        rowWidth - 4 * gap - resetSpacer - percentColumn - resetColumn - shortestTrack
    }
}
