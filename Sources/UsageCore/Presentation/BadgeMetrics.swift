import CoreGraphics

/// Where an Account Badge (or the update badge) sits on a logo `side` points square, in the menu
/// bar and the Account block's head alike: a filled circle at the bottom right, half
/// the logo wide, a clear ring round it that parts it from the logo, and the
/// letter cut out of it. The panel head (about 28 points with the email shown,
/// 16 without) and the menu bar (16 points) draw the same image, so every
/// size keeps these proportions. Coordinates run up from the bottom
/// left, as AppKit draws them.
public struct BadgeMetrics: Equatable, Sendable {
    public static let diameterRatio = 0.5
    /// The letter's font size against the circle.
    public static let letterRatio = 0.78
    /// The clear ring's width against the circle.
    public static let ringRatio = 0.115

    /// The update badge's arrow, cut out of its circle as a letter is: from
    /// tail to tip against the circle, its stroke's width against the circle,
    /// and how far each wing reaches back and out from the tip.
    public static let arrowLengthRatio = 0.5
    public static let arrowStrokeRatio = 0.17
    public static let arrowWingRatio = 0.22

    /// The corner the circle sits in. An Account Badge takes the bottom
    /// right; the update badge moves up on a logo that already has one.
    public enum Corner: Sendable {
        case bottomRight
        case topRight
    }

    public var circle: CGRect
    public var ring: Double
    public var letterSize: Double

    public init(side: Double, corner: Corner = .bottomRight) {
        self.init(width: side, height: side, corner: corner)
    }

    /// An image that is not square (the app icon's symbol) sizes the circle by
    /// its shorter side.
    public init(width: Double, height: Double, corner: Corner = .bottomRight) {
        let diameter = min(width, height) * Self.diameterRatio
        circle = CGRect(x: width - diameter, y: corner == .bottomRight ? 0 : height - diameter, width: diameter, height: diameter)
        ring = diameter * Self.ringRatio
        letterSize = diameter * Self.letterRatio
    }

    /// What the badge takes out of the logo: the circle and its clear ring.
    public var box: CGRect { circle.insetBy(dx: -ring, dy: -ring) }

    /// Where to put the text origin (the baseline's start) of a letter whose
    /// ink, measured from that origin, is `ink`, so the ink's middle is the
    /// circle's. The font's ascent and descent would centre a capital low and
    /// leave each letter off by its own shape; its ink does neither.
    public func letterOrigin(ink: CGRect) -> CGPoint {
        CGPoint(x: circle.midX - ink.midX, y: circle.midY - ink.midY)
    }

    /// The arrow's tip and tail, centred on the circle, and its wing ends.
    public var arrowTip: CGPoint { CGPoint(x: circle.midX, y: circle.midY + circle.height * Self.arrowLengthRatio / 2) }
    public var arrowTail: CGPoint { CGPoint(x: circle.midX, y: circle.midY - circle.height * Self.arrowLengthRatio / 2) }
    public var arrowWings: (left: CGPoint, right: CGPoint) {
        let reach = circle.height * Self.arrowWingRatio
        return (CGPoint(x: arrowTip.x - reach, y: arrowTip.y - reach), CGPoint(x: arrowTip.x + reach, y: arrowTip.y - reach))
    }
    public var arrowStroke: Double { circle.height * Self.arrowStrokeRatio }
}
