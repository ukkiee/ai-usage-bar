import AppKit
import UsageCore

/// Provider logos: OpenUsage's SVGs (MIT) rendered to template PNGs, see
/// Resources/Logos/NOTICE.
enum Logos {
    static let pointSize: CGFloat = 32

    @MainActor private static var cache: [Provider: NSImage] = [:]

    /// Holds the 16, 32 and 64 pixel PNGs as representations of one
    /// `pointSize` image. SwiftUI draws an NSImage at its own point size and
    /// scales that picture, so the image is as large as the largest logo shown
    /// (the sign-in screens' 32 points, 64 pixels on a Retina screen, which the
    /// panel head's 28 points also draws from); a 16-point
    /// image blown up there blurs. AppKit picks the representation for the
    /// rectangle drawn, so the menu bar's 16 points still takes 16 or 32 pixels.
    @MainActor
    static func image(for provider: Provider) -> NSImage? {
        if let cached = cache[provider] { return cached }
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize))
        for name in Logos.files(provider) {
            guard let url = resources?.url(forResource: name, withExtension: "png", subdirectory: "Logos"),
                  let rep = NSImageRep(contentsOf: url) else { return nil }
            // A PNG's point size comes from its DPI; setting it to 32 points makes
            // the 16, 32 and 64 pixel ones count as 0.5x, 1x and 2x.
            rep.size = image.size
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        cache[provider] = image
        return image
    }

    /// The PNG names, smallest first: 16, 32 and 64 pixels.
    static func files(_ provider: Provider) -> [String] {
        [provider.rawValue, provider.rawValue + "@2x", provider.rawValue + "@4x"]
    }

    /// Inside the .app the resource bundle sits in Contents/Resources (codesign
    /// rejects anything at the bundle root, where SwiftPM's accessor looks);
    /// under `swift run` it is SwiftPM's own.
    private static let resources: Bundle? = {
        if let url = Bundle.main.url(forResource: "AIUsageBar_AIUsageBar", withExtension: "bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }()
}
