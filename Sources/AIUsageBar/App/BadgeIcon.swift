import AppKit
import UsageCore

/// A Provider logo with its Account Badge: a filled
/// circle at the bottom right with the letter cut out of it, and a clear ring
/// that parts it from the logo. The update badge is the same circle with an
/// up arrow cut out instead; on a logo that has an Account Badge it takes the
/// top right corner. A template image: SwiftUI tints it with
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

    /// What a badge's circle has cut out of it.
    enum Mark: Equatable {
        case letter(String)
        case update
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor
    static func image(for provider: Provider, badge: String?, update: Bool = false) -> NSImage? {
        guard let logo = Logos.image(for: provider) else { return nil }
        let letter = badge.flatMap { $0.isEmpty ? nil : $0 }
        var marks: [(Mark, BadgeMetrics.Corner)] = letter.map { [(.letter($0), .bottomRight)] } ?? []
        if update { marks.append((.update, letter == nil ? .bottomRight : .topRight)) }
        guard !marks.isEmpty else { return logo }
        let key = provider.rawValue + "|" + (letter ?? "") + (update ? "|update" : "")
        if let cached = cache[key] { return cached }
        guard let rendered = render(logo, size: NSSize(width: size, height: size), scales: [0.5, 1, 2], marks: marks) else { return logo }
        cache[key] = rendered
        return rendered
    }

    /// `base` with the given badges, as a template image of `size` points
    /// holding one bitmap per scale. Nil when a bitmap cannot be made.
    @MainActor
    static func render(_ base: NSImage, size: NSSize, scales: [CGFloat], marks: [(Mark, BadgeMetrics.Corner)]) -> NSImage? {
        let image = NSImage(size: size)
        for scale in scales {
            guard let bitmap = render(base, size: size, scale: scale, marks: marks) else { return nil }
            image.addRepresentation(bitmap)
        }
        image.isTemplate = true
        return image
    }

    @MainActor
    private static func render(_ base: NSImage, size: NSSize, scale: CGFloat, marks: [(Mark, BadgeMetrics.Corner)]) -> NSBitmapImageRep? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()), pixelsHigh: Int((size.height * scale).rounded()),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        // The point size must be set before the context is made: the context takes
        // its scale from it, and drawing in points would otherwise fill a quarter.
        bitmap.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let cg = context.cgContext
        let full = NSRect(origin: .zero, size: size)
        base.draw(in: full)
        // A template image is drawn by its alpha alone, so every drawn pixel goes black.
        NSColor.black.set()
        full.fill(using: .sourceIn)

        for (mark, corner) in marks {
            let badge = BadgeMetrics(width: Double(size.width), height: Double(size.height), corner: corner)
            cg.setBlendMode(.clear)
            NSBezierPath(ovalIn: badge.box).fill()
            cg.setBlendMode(.normal)
            NSColor.black.setFill()
            NSBezierPath(ovalIn: badge.circle).fill()
            cg.setBlendMode(.destinationOut)
            switch mark {
            case .letter(let letter): cutLetter(letter, badge: badge, in: cg)
            case .update: cutArrow(badge: badge, in: cg)
            }
            cg.setBlendMode(.normal)
        }
        return bitmap
    }

    /// Drawn as a CoreText line from its baseline, so the letter's ink
    /// (not its line box) is what gets centred on the circle.
    private static func cutLetter(_ letter: String, badge: BadgeMetrics, in cg: CGContext) {
        let font = NSFont.systemFont(ofSize: badge.letterSize, weight: .heavy)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: NSColor.black]))
        cg.textMatrix = .identity
        cg.textPosition = .zero
        let ink = CTLineGetImageBounds(line, cg)
        cg.textPosition = badge.letterOrigin(ink: ink)
        CTLineDraw(line, cg)
    }

    private static func cutArrow(badge: BadgeMetrics, in cg: CGContext) {
        let wings = badge.arrowWings
        let path = NSBezierPath()
        path.move(to: badge.arrowTail)
        path.line(to: badge.arrowTip)
        path.move(to: wings.left)
        path.line(to: badge.arrowTip)
        path.line(to: wings.right)
        path.lineWidth = badge.arrowStroke
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.black.setStroke()
        path.stroke()
    }
}
