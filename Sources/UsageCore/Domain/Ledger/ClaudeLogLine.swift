import Foundation

/// One `assistant` line of a Claude transcript (`<home>/projects/**/*.jsonl`)
/// that counts toward the ledger.
struct ClaudeLogLine {
    var model: String
    var time: Date
    var sessionID: String?
    var counts: TokenCounts
    /// `usage.speed` and `usage.inference_geo`, which change the price.
    var speed: String?
    var inferenceGeo: String?
    /// `message.id` + `requestId`: Claude Code writes the same answer into
    /// several lines and files, and only the first one counts. nil when the line
    /// has neither, so it cannot be matched and always counts.
    var duplicateKey: String?

    /// Not a log of a real request; it carries no tokens anyone spent.
    static let syntheticModel = "<synthetic>"

    init?(_ line: Data, dates: LogDates) {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let stamp = object["timestamp"] as? String,
              let time = dates.date(stamp) else { return nil }
        let model = message["model"] as? String ?? "unknown"
        guard model != Self.syntheticModel else { return nil }

        let input = Self.int(usage["input_tokens"])
        let output = Self.int(usage["output_tokens"])
        let cacheRead = Self.int(usage["cache_read_input_tokens"])
        let cacheWrite = Self.int(usage["cache_creation_input_tokens"])
        var write5m = cacheWrite
        var write1h = 0
        if let split = usage["cache_creation"] as? [String: Any] {
            write5m = Self.int(split["ephemeral_5m_input_tokens"])
            write1h = Self.int(split["ephemeral_1h_input_tokens"])
        }
        // Fields an Int holds each can still add up past it; such a line is not a real request.
        guard let tokenUsage = Self.sum([input, output, cacheRead, cacheWrite]) else { return nil }
        self.model = model
        self.time = time
        self.sessionID = object["sessionId"] as? String
        speed = usage["speed"] as? String
        inferenceGeo = usage["inference_geo"] as? String
        self.counts = TokenCounts(
            input: input, output: output, cacheRead: cacheRead, cacheWrite5m: write5m, cacheWrite1h: write1h,
            tokenUsage: tokenUsage
        )
        let messageID = message["id"] as? String
        let requestID = object["requestId"] as? String
        duplicateKey = messageID == nil && requestID == nil ? nil : (messageID ?? "") + "\u{1F}" + (requestID ?? "")
    }

    /// A token count as written: a whole, non-negative JSON number an Int holds,
    /// else 0. Read exactly, never converted in a way that could stop the app
    /// (whole numbers are not taken through Double, which would round the largest).
    static func int(_ value: Any?) -> Int {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return 0 }
        let whole = CFNumberIsFloatType(number) ? Int(exactly: number.doubleValue) : Int(number.int64Value)
        return max(0, whole ?? 0)
    }

    /// nil when the counts add up past Int.
    static func sum(_ counts: [Int]) -> Int? {
        var total = 0
        for count in counts {
            let (next, overflow) = total.addingReportingOverflow(count)
            if overflow { return nil }
            total = next
        }
        return total
    }
}
