import Foundation

/// Per-token prices of one model, from its LiteLLM entry.
public struct ModelPrice: Equatable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    /// `provider_specific_entry`: a multiplier by the `speed` or
    /// `inference_geo` value it applies to, e.g. "fast": 2, "us": 1.1.
    public var multipliers: [String: Double]

    /// nil when the entry has no input or output price: the model is then an
    /// Unpriced Model. A missing cache price falls back to the plain input price
    /// (a missing 1-hour write price to the 5-minute one), which is what the
    /// spec gives for Codex cache writes and the closest guess for the rest.
    /// An entry with a price or multiplier that is negative or past its ceiling
    /// is damaged, and its model is unpriced rather than costed from it.
    init?(entry: [String: Any]) {
        guard let input = Self.number(entry["input_cost_per_token"]),
              let output = Self.number(entry["output_cost_per_token"]) else { return nil }
        self.input = input
        self.output = output
        cacheRead = Self.number(entry["cache_read_input_token_cost"]) ?? input
        cacheWrite5m = Self.number(entry["cache_creation_input_token_cost"]) ?? input
        cacheWrite1h = Self.number(entry["cache_creation_input_token_cost_above_1hr"]) ?? cacheWrite5m
        var multipliers: [String: Double] = [:]
        for (key, value) in entry["provider_specific_entry"] as? [String: Any] ?? [:] {
            if let factor = Self.number(value) { multipliers[key] = factor }
        }
        self.multipliers = multipliers
        guard [input, output, cacheRead, cacheWrite5m, cacheWrite1h].allSatisfy({ (0...Self.maxPerToken).contains($0) }),
              multipliers.values.allSatisfy({ (0...Self.maxMultiplier).contains($0) }) else { return nil }
    }

    /// A dollar a token, about ten thousand times the dearest measured price, and
    /// a hundredfold multiplier (measured: 2). Within both, a cost stays far inside
    /// what a Double and the panel's text can carry.
    static let maxPerToken: Double = 1
    static let maxMultiplier: Double = 100

    /// The cost of `counts`, times the multiplier of every modifier the entry
    /// has one for (a line's `speed` and `inference_geo`; any other value is ×1).
    public func cost(of counts: TokenCounts, modifiers: [String?] = []) -> Double {
        let base = Double(counts.input) * input
            + Double(counts.output) * output
            + Double(counts.cacheRead) * cacheRead
            + Double(counts.cacheWrite5m) * cacheWrite5m
            + Double(counts.cacheWrite1h) * cacheWrite1h
        return modifiers.compactMap { $0.flatMap { multipliers[$0] } }.reduce(base, *)
    }

    /// JSON numbers only: JSONSerialization hands booleans over as NSNumber too.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }
}

/// LiteLLM's `model_prices_and_context_window.json`, keeping the entries that
/// carry input and output prices.
public struct PriceTable: Equatable, Sendable {
    public var models: [String: ModelPrice]

    public init(models: [String: ModelPrice]) {
        self.models = models
    }

    /// nil when `data` is not a JSON object.
    public init?(json data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var models: [String: ModelPrice] = [:]
        for (key, value) in object {
            if let entry = value as? [String: Any], let price = ModelPrice(entry: entry) { models[key] = price }
        }
        self.init(models: models)
    }

    /// The price under the model's own name only. Keys with a region or provider
    /// prefix (`us.anthropic.…`, `azure/…`) price the same model 10–20% higher
    /// through other sellers, so they are never matched.
    public func price(for model: String) -> ModelPrice? {
        models[model]
    }
}
