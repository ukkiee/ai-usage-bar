import Foundation

/// The LiteLLM price table built into the app: scripts/bundle.sh puts a fresh
/// download here, and the repository keeps a trimmed copy (Anthropic and OpenAI
/// models under their own names, price fields only) for when that fails and
/// for `swift run`.
enum BundledPriceTable {
    static func data() -> Data? {
        // Same lookup as Logos: inside the .app the resource bundle sits in
        // Contents/Resources, under `swift run` it is SwiftPM's own.
        let bundle = Bundle.main.url(forResource: "AIUsageBar_AIUsageBar", withExtension: "bundle").flatMap(Bundle.init(url:)) ?? Bundle.module
        return bundle.url(forResource: "prices", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
    }
}
