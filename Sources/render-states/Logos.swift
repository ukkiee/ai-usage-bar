import AppKit
import UsageCore

/// The app's logos, read straight from the source tree. render-states is a
/// development tool run with `swift run` in the repository, and it cannot use
/// the app target's resource bundle. BadgeIcon.swift (shared with the app
/// through a symlink) calls this.
enum Logos {
    static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../AIUsageBar/Resources/Logos")
        .standardized

    static let pointSize: CGFloat = 32

    @MainActor private static var cache: [Provider: NSImage] = [:]

    /// Every pixel size in one `pointSize` image, as the app loads them, so the
    /// 2x pictures of the panel head show the 64 pixel logo.
    @MainActor
    static func image(for provider: Provider) -> NSImage? {
        if let cached = cache[provider] { return cached }
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize))
        for name in [provider.rawValue, provider.rawValue + "@2x", provider.rawValue + "@4x"] {
            guard let rep = NSImageRep(contentsOf: folder.appendingPathComponent(name + ".png")) else { return nil }
            rep.size = image.size
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        cache[provider] = image
        return image
    }
}
