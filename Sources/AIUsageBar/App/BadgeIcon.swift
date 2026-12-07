import AppKit
import UsageCore

/// A Provider logo with its Account Badge, as in the prototype icons: a filled
/// circle at the bottom right with the letter cut out of it, and a clear ring
/// that parts it from the logo. A template image: SwiftUI tints it with
/// `.renderingMode(.template)`, the Menu-Bar Item through `MenuBarTitle.tinted`.
///
/// As large as the logo (`Logos.pointSize`, 32 points) and drawn into one
/// bitmap per pixel size (16, 32 and 64 pixels), each from the logo
/// representation of that size, so the badge stays as sharp as the logo in the
/// menu bar's 16 points and in the panel head's 28 points on a Retina screen.
/// The ring and letter are cut with clear and destination-out blending, which
/// needs a bitmap of its own rather than a drawing handler run into whatever
/// context the image is drawn in.
enum BadgeIcon {
    static let size: CGFloat = Logos.pointSize

    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor
    static func image(for provider: Provider, badge: String?) -> NSImage? {
        guard let logo = Logos.image(for: provider) else { return nil }
        guard let letter = badge, !letter.isEmpty else { return logo }
        let key = provider.rawValue + "|" + letter
        if let cached = cache[key] { return cached }
        guard let rendered = render(logo: logo, letter: letter) else { return logo }
        cache[key] = rendered
        return rendered
    }

    @MainActor
    private static func render(logo: NSImage, letter: String) -> NSImage? {
        let image = NSImage(size: NSSize(width: size, height: size))
        for scale: CGFloat in [0.5, 1, 2] {
            guard let bitmap = render(logo: logo, letter: letter, scale: scale) else { return nil }
            image.addRepresentation(bitmap)
        }
        image.isTemplate = true
        return image
    }

    @MainActor
    private static func render(logo: NSImage, letter: String, scale: CGFloat) -> NSBitmapImageRep? {
        let pixels = Int(size * scale)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        // The point size must be set before the context is made: the context takes
        // its scale from it, and drawing in points would otherwise fill a quarter.
        bitmap.size = NSSize(width: size, height: size)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let cg = context.cgContext
        let full = NSRect(x: 0, y: 0, width: size, height: size)
        logo.draw(in: full)
        // A template image is drawn by its alpha alone, so every drawn pixel goes black.
        NSColor.black.set()
        full.fill(using: .sourceIn)

        let badge = BadgeMetrics(side: Double(size))
        cg.setBlendMode(.clear)
        NSBezierPath(ovalIn: badge.box).fill()
        cg.setBlendMode(.normal)
        NSColor.black.setFill()
        NSBezierPath(ovalIn: badge.circle).fill()

        // Drawn as a CoreText line from its baseline, so the letter's ink
        // (not its line box) is what gets centred on the circle.
        let font = NSFont.systemFont(ofSize: badge.letterSize, weight: .heavy)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: NSColor.black]))
        cg.textMatrix = .identity
        cg.textPosition = .zero
        let ink = CTLineGetImageBounds(line, cg)
        cg.setBlendMode(.destinationOut)
        cg.textPosition = badge.letterOrigin(ink: ink)
        CTLineDraw(line, cg)

        return bitmap
    }
}
