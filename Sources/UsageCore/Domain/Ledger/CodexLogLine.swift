import Foundation

/// The lines of a Codex rollout (`<home>/sessions/**/rollout-*.jsonl`) the
/// ledger reads.
enum CodexLogLine {
    /// The first line: who started the session.
    case sessionMeta(creator: String?)
    /// A new turn, and the model it runs on.
    case turnContext(model: String)
    /// `token_count` with its running total for the rollout and the last request's
    /// own usage. One with `info: null` is not a token count and is skipped.
    case tokenCount(time: Date, total: CodexTokens, last: CodexTokens)

    init?(_ line: Data, dates: LogDates) {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let payload = object["payload"] as? [String: Any] else { return nil }
        switch object["type"] as? String {
        case "session_meta":
            self = .sessionMeta(creator: payload["creator_account_id"] as? String)
        case "turn_context":
            guard let model = payload["model"] as? String else { return nil }
            self = .turnContext(model: model)
        case "event_msg":
            guard payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let total = (info["total_token_usage"] as? [String: Any]).map(CodexTokens.init),
                  let stamp = object["timestamp"] as? String,
                  let time = dates.date(stamp) else { return nil }
            let last = (info["last_token_usage"] as? [String: Any]).map(CodexTokens.init) ?? CodexTokens()
            self = .tokenCount(time: time, total: total, last: last)
        default:
            return nil
        }
    }
}

/// Codex's token fields as written: `input` includes `cached`, `output`
/// includes reasoning, `total` = input + output. Every field is read as
/// `ClaudeLogLine.int` reads it, never below 0, so the differences below cannot overflow.
struct CodexTokens: Equatable, Sendable {
    var input = 0
    var cached = 0
    var cacheWrite = 0
    var output = 0
    var total = 0

    init() {}

    init(_ fields: [String: Any]) {
        input = ClaudeLogLine.int(fields["input_tokens"])
        cached = ClaudeLogLine.int(fields["cached_input_tokens"])
        cacheWrite = ClaudeLogLine.int(fields["cache_write_input_tokens"])
        output = ClaudeLogLine.int(fields["output_tokens"])
        total = ClaudeLogLine.int(fields["total_tokens"])
    }

    /// Field by field how far `self` is past `earlier`; a field that went down adds nothing.
    func since(_ earlier: CodexTokens) -> CodexTokens {
        var grown = CodexTokens()
        grown.input = max(0, input - earlier.input)
        grown.cached = max(0, cached - earlier.cached)
        grown.cacheWrite = max(0, cacheWrite - earlier.cacheWrite)
        grown.output = max(0, output - earlier.output)
        grown.total = max(0, total - earlier.total)
        return grown
    }

    var counts: TokenCounts {
        TokenCounts(
            input: max(0, input - cached), output: output, cacheRead: cached,
            cacheWrite5m: cacheWrite, cacheWrite1h: 0, tokenUsage: total
        )
    }
}

/// How far one rollout has been read: whose it is, the current model, and the
/// running total of the last token count.
struct CodexRollout: Sendable {
    /// Events before any `turn_context` name no model.
    static let unknownModel = "unknown"

    var account: String?
    var model: String?
    var previous: CodexTokens?

    /// The tokens one event adds. The running total also carries what a forked
    /// rollout inherited from its parent, so the first event counts only its own
    /// last usage; after that, how far the total grew, which also counts events
    /// whose last usage has every field 0 but the total.
    mutating func advance(total: CodexTokens, last: CodexTokens) -> TokenCounts {
        defer { previous = total }
        guard let previous else { return last.counts }
        return total.since(previous).counts
    }
}
