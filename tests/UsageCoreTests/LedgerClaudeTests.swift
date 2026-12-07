import Foundation
import Testing
@testable import UsageCore

/// Claude transcripts into the token ledger (AC-21): the four fields, the cache
/// write split, duplicate lines, `<synthetic>`, and which Account a line belongs to.
@Suite struct LedgerClaudeTests {
    /// 2026-12-01 12:00 in Seoul. Every line below is on 2026-11-30 Seoul time.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    func engine() -> UsageEngine { UsageEngine(environment: machine.environment) }

    @Test func eachAssistantLineCountsOnceByMessageAndRequest() async {
        machine.makeClaudeAccount(".claude")
        let session = "s-1"
        let time = "2026-11-30T01:00:00Z"
        let first = LedgerLog.claude(id: "m1", request: "r1", session: session, at: time, input: 10, output: 20, cacheRead: 300, write5m: 40)
        let retried = LedgerLog.claude(id: "m1", request: "r2", session: session, at: time, input: 1, output: 2, cacheRead: 3, write1h: 400)
        machine.writeLog([
            first,
            first,                                                          // the same line written twice
            retried,                                                        // same message, another request
            LedgerLog.claude(id: "m9", request: "r9", session: session, at: time, model: "<synthetic>", input: 1000, output: 1000),
            LedgerLog.claude(id: "m3", request: "r3", session: session, at: time, model: "claude-sonnet-5-5", input: 5, output: 6, cacheRead: 7, write5m: 8, split: false),
        ], to: ".claude/projects/-work/s-1.jsonl")
        machine.writeLog([
            retried,                                                        // a subagent file repeating a line
            LedgerLog.claude(id: "m2", request: "r4", session: session, at: time, input: 100),
        ], to: ".claude/projects/-work/s-1/subagents/agent-1.jsonl")

        let ledger = await machine.readLedger(engine())
        let byModel = ledger.usageByModel(account: machine.path(".claude"), period: .last7Days)

        // opus: input 10 + 1 + 100, output 20 + 2, read 300 + 3, 5m 40, 1h 400.
        #expect(byModel["claude-opus-5-5"] == TokenCounts(input: 111, output: 22, cacheRead: 303, cacheWrite5m: 40, cacheWrite1h: 400, tokenUsage: 876))
        // A line with no 5m/1h breakdown is all 5-minute writes.
        #expect(byModel["claude-sonnet-5-5"] == TokenCounts(input: 5, output: 6, cacheRead: 7, cacheWrite5m: 8, cacheWrite1h: 0, tokenUsage: 26))
        #expect(byModel.count == 2)
    }

    // MARK: Which Account a line belongs to

    /// `.claude-sub/projects` is a link to `.claude/projects`, as measured.
    func shareTheProjectsFolder() {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeFolder(".claude/projects")
        machine.symlink(".claude-sub/projects", to: machine.path(".claude/projects"))
    }

    /// Token Usage only, from `input_tokens`, each line a power of two so any
    /// mix-up shows in the sums.
    func line(_ id: String, _ session: String, at time: String, _ tokens: Int, entrypoint: String = "cli") -> String {
        LedgerLog.claude(id: id, request: "req-" + id, session: session, at: time, input: tokens, entrypoint: entrypoint)
    }

    @Test func aSharedFolderIsSplitByHistoryAndAMessageByThePromptBeforeIt() async {
        shareTheProjectsFolder()
        // Seoul 2026-11-30: prompts at 10:00 and 11:00.
        machine.writeLog([
            LedgerLog.prompt(session: "only-main", at: "2026-11-30T01:00:00Z"),
            LedgerLog.prompt(session: "both", at: "2026-11-30T01:00:00Z"),
        ], to: ".claude/history.jsonl")
        machine.writeLog([
            LedgerLog.prompt(session: "only-sub", at: "2026-11-30T01:00:00Z"),
            LedgerLog.prompt(session: "both", at: "2026-11-30T02:00:00Z"),
        ], to: ".claude-sub/history.jsonl")
        machine.writeLog([line("a", "only-main", at: "2026-11-30T00:00:00Z", 1)], to: ".claude/projects/-w/only-main.jsonl")
        machine.writeLog([line("b", "only-sub", at: "2026-11-30T00:00:00Z", 2)], to: ".claude/projects/-w/only-sub.jsonl")
        machine.writeLog([
            line("c", "both", at: "2026-11-30T00:30:00Z", 4),               // before the first prompt (.claude)
            line("d", "both", at: "2026-11-30T01:30:00Z", 8),               // after .claude's prompt
            line("e", "both", at: "2026-11-30T02:30:00Z", 16),              // after .claude-sub's prompt
        ], to: ".claude/projects/-w/both.jsonl")
        machine.writeLog([line("f", "headless", at: "2026-11-30T00:00:00Z", 32, entrypoint: "sdk-cli")], to: ".claude/projects/-w/headless.jsonl")

        let ledger = await machine.readLedger(engine())

        // .claude: 1 + 4 + 8 + 32 (the session in no history goes to the folder's owner).
        #expect(ledger.usage(account: machine.path(".claude"), period: .today).tokenUsage == 0)
        #expect(ledger.usage(account: machine.path(".claude"), period: .last7Days).tokenUsage == 45)
        // .claude-sub: 2 + 16.
        #expect(ledger.usage(account: machine.path(".claude-sub"), period: .last7Days).tokenUsage == 18)
    }

    @Test func aSessionInNoHistoryGoesToTheAccountWhoseOwnFolderItIs() async {
        // The other way round from the measured Mac: the first Claude Account links
        // to the second one's folder.
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeFolder(".claude-sub/projects")
        machine.symlink(".claude/projects", to: machine.path(".claude-sub/projects"))
        machine.writeLog([line("j", "headless", at: "2026-11-30T02:00:00Z", 512, entrypoint: "sdk-cli")], to: ".claude-sub/projects/-w/headless.jsonl")

        let ledger = await machine.readLedger(engine())

        #expect(ledger.usage(account: machine.path(".claude"), period: .last7Days).tokenUsage == 0)
        #expect(ledger.usage(account: machine.path(".claude-sub"), period: .last7Days).tokenUsage == 512)
    }

    @Test func withNoFolderOwnerASessionInNoHistoryGoesToTheFirstClaudeAccount() async {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeClaudeAccount(".claude-solo")
        machine.makeFolder("shared-projects")
        machine.makeFolder(".claude-solo/projects")
        machine.symlink(".claude/projects", to: machine.path("shared-projects"))
        machine.symlink(".claude-sub/projects", to: machine.path("shared-projects"))
        machine.writeLog([
            LedgerLog.prompt(session: "in-solo", at: "2026-11-30T01:00:00Z"),
        ], to: ".claude/history.jsonl")
        machine.writeLog([
            LedgerLog.prompt(session: "only-sub", at: "2026-11-30T01:00:00Z"),
        ], to: ".claude-sub/history.jsonl")
        machine.writeLog([line("g", "headless", at: "2026-11-30T02:00:00Z", 64, entrypoint: "sdk-cli")], to: "shared-projects/-w/headless.jsonl")
        machine.writeLog([line("h", "only-sub", at: "2026-11-30T02:00:00Z", 128)], to: "shared-projects/-w/only-sub.jsonl")
        // A folder only one Account uses is that Account's, whatever the histories say.
        machine.writeLog([line("i", "in-solo", at: "2026-11-30T02:00:00Z", 256)], to: ".claude-solo/projects/-w/in-solo.jsonl")

        let ledger = await machine.readLedger(engine())

        #expect(ledger.usage(account: machine.path(".claude"), period: .last7Days).tokenUsage == 64)
        #expect(ledger.usage(account: machine.path(".claude-sub"), period: .last7Days).tokenUsage == 128)
        #expect(ledger.usage(account: machine.path(".claude-solo"), period: .last7Days).tokenUsage == 256)
    }
}
