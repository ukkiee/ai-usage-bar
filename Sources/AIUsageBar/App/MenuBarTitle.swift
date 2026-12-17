import AppKit
import UsageCore

/// The Menu-Bar Item's content as StatusItemController puts it on the status
/// item's button. render-states draws this same title (through a symlink), so
/// its menu-bar picture shows what the menu bar shows.
enum MenuBarTitle {
    static let logoSide: CGFloat = 16
    /// The logo PNGs keep this much clear inside their square on every side
    /// (6 of 64 pixels).
    static let logoInset: CGFloat = 1.5

    /// Each Account's logo with its Account Badge, then its text, as one image.
    /// The update badge goes on the first logo, inside its square, so the
    /// title keeps its width when the badge comes or goes.
    ///
    /// An image, not the button's title: the menu bar sets a title on its text
    /// baseline, which leaves digits and logos above the middle of the item and
    /// of the highlight drawn on a click, and it centres an image. Here every
    /// logo is centred on the image's middle and the digits on their cap
    /// height, and the image runs from the first logo's ink to the last
    /// text's, so the item's padding is the same on both sides.
    @MainActor
    static func make(_ model: MenuBarModel) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        let gap = NSAttributedString(string: "  ").size().width
        var pieces: [(logo: NSImage?, logoX: CGFloat, text: NSAttributedString, textX: CGFloat)] = []
        var x = -logoInset
        for (index, entry) in model.items.enumerated() {
            if index > 0 { x += gap }
            let logoX = x
            x += logoSide + space
            let text = NSAttributedString(string: entry.text, attributes: [.font: font, .foregroundColor: color(for: entry.tone)])
            let update = model.showsUpdateBadge && index == 0
            pieces.append((BadgeIcon.image(for: entry.provider, badge: entry.badge, update: update).map(tinted), logoX, text, x))
            if index == model.items.count - 1 {
                // Glyphs can end short of their advance ("–" by about a point).
                let unbounded = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
                x += text.boundingRect(with: unbounded, options: [.usesLineFragmentOrigin, .usesDeviceMetrics]).maxX
            } else {
                x += text.size().width
            }
        }
        return NSImage(size: NSSize(width: max(0, x), height: logoSide), flipped: false) { rect in
            let baseline = (rect.height - font.capHeight) / 2
            for piece in pieces {
                piece.logo?.draw(in: NSRect(x: piece.logoX, y: 0, width: logoSide, height: logoSide))
                // draw(at:) takes the bottom of the line, the descender below the baseline.
                piece.text.draw(at: NSPoint(x: piece.textX, y: baseline + font.descender))
            }
            return true
        }
    }

    /// Shown alone when no Account is shown. Set as the button's image, where
    /// the menu bar tints a template itself, also under the press highlight.
    /// With `update` the badge is cut into the symbol's own bounds, so the
    /// item keeps its width; the symbol's alignment rect is kept so it sits
    /// where the bare symbol does.
    @MainActor
    static func appIcon(update: Bool = false) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: localized("AI 사용량", en: "AI usage")) else {
            return nil
        }
        symbol.isTemplate = true
        guard update else { return symbol }
        if let badged = badgedAppIcon { return badged }
        guard let badged = BadgeIcon.render(symbol, size: symbol.size, scales: [1, 2, 3], marks: [(.update, .bottomRight)]) else { return symbol }
        badged.alignmentRect = symbol.alignmentRect
        badged.accessibilityDescription = symbol.accessibilityDescription
        badgedAppIcon = badged
        return badged
    }

    @MainActor private static var badgedAppIcon: NSImage?

    /// A template image filled with `labelColor` each time it is drawn.
    ///
    /// The menu bar tints a template set as the button's image but not one drawn
    /// inside another image: there it is drawn by its alpha alone, black even on
    /// a dark menu bar. The handler runs at every draw under the appearance
    /// current then, which for the button is the menu bar's, so the logo follows
    /// the menu bar turning light or dark without the title being made again.
    /// `labelColor` is the colour of the title's neutral text ("–"), so a logo
    /// reads as that text does.
    static func tinted(_ template: NSImage) -> NSImage {
        NSImage(size: template.size, flipped: false) { rect in
            template.draw(in: rect)
            NSColor.labelColor.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    private static func color(for tone: MenuBarTone) -> NSColor {
        switch tone {
        case .level(let level):
            NSColor.dynamic(dark: Palette.text(level, .dark), light: Palette.text(level, .light))
        case .stale:
            NSColor.dynamic(dark: Palette.staleText(.dark), light: Palette.staleText(.light))
        case .neutral:
            .labelColor
        }
    }
}

extension NSColor {
    static func dynamic(dark: RGB, light: RGB) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255, alpha: 1)
        }
    }
}
