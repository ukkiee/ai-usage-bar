import CoreGraphics

/// Each screen's fit as last measured, with the values its page was made from.
///
/// Measuring lays a whole page out off screen, which takes about as long as
/// drawing it, and a move to a screen measures it before the slide can start.
/// A page made from the same values under the same height cap fits the same,
/// so its fit is taken from here instead. The values are every one the page's
/// view is made from but its actions: one left out would keep a fit the page
/// has since outgrown.
public struct PanelFits<Fit> {
    private var kept: [PanelScreen: (shows: [any Equatable], maxHeight: CGFloat, fit: Fit)] = [:]

    public init() {}

    /// The fit of `screen`'s page made from `shows` under `maxHeight`: the
    /// one kept for it, else what `measure` gives, kept from then on.
    public mutating func fit(_ screen: PanelScreen, showing shows: [any Equatable], maxHeight: CGFloat, measure: () -> Fit) -> Fit {
        if let last = kept[screen], last.maxHeight == maxHeight, Self.same(last.shows, shows) {
            return last.fit
        }
        let fit = measure()
        kept[screen] = (shows, maxHeight, fit)
        return fit
    }

    private static func same(_ a: [any Equatable], _ b: [any Equatable]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { equal($0, $1) }
    }

    /// Values of different types are never equal.
    private static func equal(_ a: any Equatable, _ b: any Equatable) -> Bool {
        func compare<T: Equatable>(_ a: T) -> Bool { (b as? T) == a }
        return compare(a)
    }
}
