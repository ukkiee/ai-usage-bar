import Foundation
@testable import UsageCore
import UsageAdapters

/// The ledger reads byte ranges; the recording file system serves them from disk
/// the way the live one does, so the tests go through the same seek-and-read path.
extension RecordingFileSystem: LogFileReading {
    func fileInfo(atPath path: String) -> LogFileInfo? { LocalFileSystem().fileInfo(atPath: path) }
    func openLog(atPath path: String) throws -> any OpenLogFile { try LocalFileSystem().openLog(atPath: path) }
}

/// An opened log that calls `beforeRead` with the offset ahead of each read
/// and `afterRead` with the offset and what each read brought.
final class WatchedLogFile: OpenLogFile {
    let base: any OpenLogFile
    let beforeRead: (UInt64) throws -> Void
    let afterRead: (UInt64, Data) -> Void

    init(_ base: any OpenLogFile, beforeRead: @escaping (UInt64) throws -> Void = { _ in }, afterRead: @escaping (UInt64, Data) -> Void = { _, _ in }) {
        self.base = base
        self.beforeRead = beforeRead
        self.afterRead = afterRead
    }

    var identity: LogFileIdentity? { base.identity }

    func read(from offset: UInt64, upTo count: Int) throws -> Data {
        try beforeRead(offset)
        let data = try base.read(from: offset, upTo: count)
        afterRead(offset, data)
        return data
    }
}

func iso(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

extension LedgerSource {
    static func claude(_ home: String) -> LedgerSource {
        LedgerSource(account: AccountSnapshot(provider: .claude, home: home, name: "claude", isDefault: true), login: nil)
    }

    static func codex(_ home: String, accountID: String) -> LedgerSource {
        LedgerSource(account: AccountSnapshot(provider: .codex, home: home, name: "codex", isDefault: true),
                     login: .codex(CodexAuth(accessToken: "token", accountID: accountID)))
    }
}

extension FakeMachine {
    /// The fake machine's environment in another time zone, as after the user changed it.
    func environment(timeZone identifier: String) -> Environment {
        var environment = self.environment
        environment.timeZone = TimeZone(identifier: identifier)!
        return environment
    }

    /// Moves a log the way archiving or unarchiving does: a rename, same file.
    func moveLog(_ from: String, to: String) {
        let target = path(to)
        try! FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! FileManager.default.moveItem(atPath: path(from), toPath: target)
    }
}

extension FakeMachine {
    /// Writes `lines` as a whole new file, each ending in a newline.
    func writeLog(_ lines: [String], to folder: String) {
        let path = self.path(folder)
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! Data(lines.map { $0 + "\n" }.joined().utf8).write(to: URL(fileURLWithPath: path))
    }

    /// Appends raw text (newlines are the caller's) to a log under the home folder.
    func appendLog(_ text: String, to folder: String) {
        let handle = FileHandle(forWritingAtPath: path(folder))!
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        handle.closeFile()
    }

    /// One refresh, then whatever the background first read of the logs adds.
    func readLedger(_ engine: UsageEngine) async -> TokenLedger {
        await engine.refresh()
        return await engine.waitForTokenLedger().tokenLedger!
    }
}

/// Small hand-made log lines in the shapes of the measured samples (spec 8).
enum LedgerLog {
    /// An `assistant` transcript line. `write5m` and `write1h` add up to
    /// `cache_creation_input_tokens`; without `split` the line carries no
    /// `cache_creation` breakdown, as older lines do.
    static func claude(
        id: String, request: String, session: String, at time: String,
        model: String = "claude-opus-5-5",
        input: Int = 0, output: Int = 0, cacheRead: Int = 0, write5m: Int = 0, write1h: Int = 0,
        split: Bool = true, entrypoint: String = "cli"
    ) -> String {
        var line = Fixture.json("claude-transcript.json")
        var message = line["message"] as! [String: Any]
        var usage = message["usage"] as! [String: Any]
        usage["input_tokens"] = input
        usage["output_tokens"] = output
        usage["cache_read_input_tokens"] = cacheRead
        usage["cache_creation_input_tokens"] = write5m + write1h
        if split {
            usage["cache_creation"] = ["ephemeral_5m_input_tokens": write5m, "ephemeral_1h_input_tokens": write1h]
        } else {
            usage.removeValue(forKey: "cache_creation")
        }
        usage.removeValue(forKey: "iterations")
        message["usage"] = usage
        message["model"] = model
        message["id"] = id
        line["message"] = message
        line["requestId"] = request
        line["sessionId"] = session
        line["session_id"] = session
        line["timestamp"] = time
        line["entrypoint"] = entrypoint
        return text(line)
    }

    /// A `history.jsonl` line: one prompt the user typed in `session`.
    static func prompt(session: String, at time: String) -> String {
        var line = Fixture.json("claude-history.json")
        line["sessionId"] = session
        line["timestamp"] = Int((iso(time).timeIntervalSince1970 * 1000).rounded())
        return text(line)
    }

    static func sessionMeta(creator: String?, at time: String) -> String {
        var line = Fixture.json("codex-session-meta.json")
        var payload = line["payload"] as! [String: Any]
        payload["creator_account_id"] = creator ?? NSNull()
        line["payload"] = payload
        line["timestamp"] = time
        return text(line)
    }

    static func turnContext(model: String, at time: String) -> String {
        var line = Fixture.json("codex-turn-context.json")
        var payload = line["payload"] as! [String: Any]
        payload["model"] = model
        line["payload"] = payload
        line["timestamp"] = time
        return text(line)
    }

    /// Codex token fields in rollout order: input (cache included), cached input,
    /// cache write, output, total.
    struct Usage {
        var input = 0, cached = 0, cacheWrite = 0, output = 0, total = 0
        var json: [String: Any] {
            ["input_tokens": input, "cached_input_tokens": cached, "cache_write_input_tokens": cacheWrite,
             "output_tokens": output, "reasoning_output_tokens": 0, "total_tokens": total]
        }
    }

    static func tokenCount(at time: String, total: Usage, last: Usage) -> String {
        var line = Fixture.json("codex-token-count.json")
        var payload = line["payload"] as! [String: Any]
        var info = payload["info"] as! [String: Any]
        info["total_token_usage"] = total.json
        info["last_token_usage"] = last.json
        payload["info"] = info
        line["payload"] = payload
        line["timestamp"] = time
        return text(line)
    }

    static func tokenCountWithoutInfo(at time: String) -> String {
        var line = Fixture.json("codex-token-count.json")
        var payload = line["payload"] as! [String: Any]
        payload["info"] = NSNull()
        line["payload"] = payload
        line["timestamp"] = time
        return text(line)
    }

    private static func text(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }
}
