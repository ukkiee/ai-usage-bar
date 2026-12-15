import CoreGraphics

/// Where an Account Badge sits on a logo `side` points square, in the menu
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

    public var circle: CGRect
    public var ring: Double
    public var letterSize: Double

    public init(side: Double) {
        let diameter = side * Self.diameterRatio
        circle = CGRect(x: side - diameter, y: 0, width: diameter, height: diameter)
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
}
