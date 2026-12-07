import Foundation

/// The prompts each Claude Account's `history.jsonl` records, by session. When
/// several Accounts share one transcript folder this is what tells their
/// sessions apart.
struct ClaudePrompts {
    struct Prompt {
        var time: Date
        var home: String
    }

    private var sessions: [String: [Prompt]] = [:]

    mutating func add(session: String, at time: Date, home: String) {
        var list = sessions[session, default: []]
        // History files are written in time order, so this is almost always an append.
        let index = list.lastIndex { $0.time <= time }.map { $0 + 1 } ?? 0
        list.insert(Prompt(time: time, home: home), at: index)
        sessions[session] = list
    }

    mutating func forget(_ home: String) {
        for session in sessions.keys {
            sessions[session]?.removeAll { $0.home == home }
        }
    }

    /// Which of `homes` a message at `time` in `session` belongs to: the home of
    /// the last prompt at or before it, or of the first prompt for a message
    /// before any (Q-A1). nil when none of `homes` has the session in its history.
    func home(of session: String?, at time: Date, among homes: [String]) -> String? {
        guard let session, let list = sessions[session] else { return nil }
        let mine = list.filter { homes.contains($0.home) }
        guard let first = mine.first else { return nil }
        return mine.last { $0.time <= time }?.home ?? first.home
    }
}
