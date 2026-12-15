import AppKit
import UsageCore

/// The Menu-Bar Item's content as StatusItemController puts it on the status
/// item's button. render-states draws this same title (through a symlink), so
/// its menu-bar picture shows what the menu bar shows.
enum MenuBarTitle {
    /// Each Account's logo with its Account Badge, then its text.
    @MainActor
    static func make(_ model: MenuBarModel) -> NSAttributedString {
        let title = NSMutableAttributedString()
        for (index, entry) in model.items.enumerated() {
            if index > 0 { title.append(NSAttributedString(string: "  ")) }
            title.append(logo(for: entry))
            title.append(NSAttributedString(string: " " + entry.text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
                .foregroundColor: color(for: entry.tone),
            ]))
        }
        return title
    }

    /// Shown alone when no Account is shown. Set as the button's image, where
    /// the menu bar tints a template itself.
    static func appIcon() -> NSImage? {
        let image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: localized("AI 사용량", en: "AI usage"))
        image?.isTemplate = true
        return image
    }

    /// A template image filled with `labelColor` each time it is drawn.
    ///
    /// The menu bar tints a template set as the button's image but not one inside
    /// an attributed title: there it is drawn by its alpha alone, black even on a
    /// dark menu bar, and `.foregroundColor` does not reach it. The handler runs
    /// at every draw under the appearance current then, which for the button is
    /// the menu bar's, so the logo follows the menu bar turning light or dark
    /// without the title being made again. `labelColor` is the colour of the
    /// title's neutral text ("–"), so a logo reads as that text does.
    static func tinted(_ template: NSImage) -> NSImage {
        NSImage(size: template.size, flipped: false) { rect in
            template.draw(in: rect)
            NSColor.labelColor.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    @MainActor
    private static func logo(for entry: MenuBarEntry) -> NSAttributedString {
        let attachment = NSTextAttachment()
        if let image = BadgeIcon.image(for: entry.provider, badge: entry.badge) {
            attachment.image = tinted(image)
            attachment.bounds = CGRect(x: 0, y: -3, width: 16, height: 16)
        }
        return NSAttributedString(attachment: attachment)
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
