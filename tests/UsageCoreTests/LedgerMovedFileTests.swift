import Foundation
import Testing
@testable import UsageCore

/// A log that moves to another path while the app runs (Codex archiving a
/// rollout into `archived_sessions`, or back) is the same file: its tokens stay
/// counted once and reading goes on from where it stopped (AC-21, AC-22).
@Suite struct LedgerMovedFileTests {
    /// 2026-12-01 12:00 in Seoul. Every line below is on 2026-11-30 Seoul time.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    typealias Usage = LedgerLog.Usage

    var codex: String { machine.path(".codex") }
    let live = ".codex/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl"
    let archived = ".codex/archived_sessions/rollout-2026-11-30T09-00-00-a.jsonl"

    func codexTokens(_ snapshot: Snapshot) -> Int? {
        snapshot.tokenLedger?.usage(account: codex, period: .last7Days).tokenUsage
    }

    @Test func aRolloutMovedToArchivedSessionsAndBackIsCountedOnce() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T00:00:00Z"),
            LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: 100, total: 100), last: Usage(input: 100, total: 100)),
        ], to: live)
        let engine = UsageEngine(environment: machine.environment)
        #expect(await machine.readLedger(engine).usage(account: codex, period: .last7Days).tokenUsage == 100)

        machine.moveLog(live, to: archived)
        #expect(codexTokens(await engine.refresh()) == 100)

        // Read on from where it stopped: the running total carries over, so only the 50 it grew by count.
        machine.appendLog(LedgerLog.tokenCount(at: "2026-11-30T00:00:03Z", total: Usage(input: 150, total: 150), last: Usage(input: 50, total: 50)) + "\n", to: archived)
        #expect(codexTokens(await engine.refresh()) == 150)

        machine.moveLog(archived, to: live)
        #expect(codexTokens(await engine.refresh()) == 150)
    }

    @Test func aTranscriptMovedToAnotherFolderIsCountedOnceEvenWithoutIDs() async throws {
        machine.makeClaudeAccount(".claude")
        // No message.id or requestId: nothing but the file itself tells the line was read.
        var object = try #require(try JSONSerialization.jsonObject(with: Data(LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T01:00:00Z", input: 7).utf8)) as? [String: Any])
        var message = try #require(object["message"] as? [String: Any])
        message.removeValue(forKey: "id")
        object["message"] = message
        object.removeValue(forKey: "requestId")
        let line = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        machine.writeLog([line], to: ".claude/projects/-w/a.jsonl")
        let engine = UsageEngine(environment: machine.environment)
        let claude = machine.path(".claude")
        #expect(await machine.readLedger(engine).usage(account: claude, period: .last7Days).tokenUsage == 7)

        machine.moveLog(".claude/projects/-w/a.jsonl", to: ".claude/projects/-x/a.jsonl")
        #expect(await engine.refresh().tokenLedger?.usage(account: claude, period: .last7Days).tokenUsage == 7)
    }

    @Test func aCopyIsAnotherFileAndCountsAgain() async {
        // Two Accounts' own folders holding the same rollout name (one home copied
        // from the other) are two files, not one moved back and forth.
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.makeCodexAccount(".codex-b", accountID: "acct-b")
        let lines = [
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T00:00:00Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: 100, total: 100), last: Usage(input: 100, total: 100)),
        ]
        machine.writeLog(lines, to: live)
        machine.writeLog(lines, to: ".codex-b/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl")
        let engine = UsageEngine(environment: machine.environment)
        #expect(await machine.readLedger(engine).usage(account: codex, period: .last7Days).tokenUsage == 200)
        #expect(codexTokens(await engine.refresh()) == 200)
        #expect(codexTokens(await engine.refresh()) == 200)
    }
}
