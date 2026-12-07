import Foundation
import Testing
@testable import UsageCore

/// Reading the logs (AC-23): the first read runs in the background and the
/// snapshot says so; after it, a refresh adds only complete lines appended
/// since, and a file that got shorter is taken out and read again.
@Suite struct LedgerIncrementalTests {
    /// 2026-12-01 12:00 in Seoul. Every line below is on 2026-11-30 Seoul time.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    func engine() -> UsageEngine { UsageEngine(environment: machine.environment) }

    /// Token Usage only, each line a power of two so any line counted twice or
    /// missed shows in the sum.
    func line(_ id: String, _ tokens: Int) -> String {
        LedgerLog.claude(id: id, request: "req-" + id, session: "s", at: "2026-11-30T01:00:00Z", input: tokens)
    }

    var account: String { machine.path(".claude") }
    let fileA = ".claude/projects/-w/a.jsonl"
    let fileB = ".claude/projects/-w/b.jsonl"

    func tokens(_ snapshot: Snapshot) -> Int? {
        snapshot.tokenLedger?.usage(account: account, period: .last7Days).tokenUsage
    }

    @Test func theFirstReadRunsInTheBackgroundAndTheSnapshotSaysSo() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([line("m1", 1)], to: fileA)
        let engine = engine()

        let during = await engine.refresh()
        #expect(during.isReadingTokenLedger)
        #expect(during.tokenLedger == nil)

        let after = await engine.waitForTokenLedger()
        #expect(!after.isReadingTokenLedger)
        #expect(tokens(after) == 1)
    }

    @Test func aRefreshAddsOnlyCompleteLinesAppendedSinceTheLastRead() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([line("m1", 1), line("m2", 2)], to: fileA)
        machine.writeLog([line("m1", 1), line("m3", 4)], to: fileB)          // m1 again: counted once
        let engine = engine()
        #expect(await machine.readLedger(engine).usage(account: account, period: .last7Days).tokenUsage == 7)

        machine.appendLog([line("m4", 8), line("m5", 16), line("m6", 32)].map { $0 + "\n" }.joined(), to: fileA)
        let appended = await engine.refresh()
        #expect(!appended.isReadingTokenLedger)
        #expect(tokens(appended) == 63)

        // The CLI has not finished the line yet: it waits for its newline.
        machine.appendLog(line("m7", 64), to: fileA)
        #expect(tokens(await engine.refresh()) == 63)
        machine.appendLog("\n", to: fileA)
        #expect(tokens(await engine.refresh()) == 127)
    }

    @Test func aFileThatGotShorterIsTakenOutAndReadAgain() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([line("m1", 1), line("m2", 2), line("m4", 8)], to: fileA)
        machine.writeLog([line("m1", 1), line("m3", 4)], to: fileB)          // m1 was a's to count
        let engine = engine()
        #expect(await machine.readLedger(engine).usage(account: account, period: .last7Days).tokenUsage == 15)

        // Rewritten shorter, still holding m1: a's 1 + 2 + 8 come out, then m1
        // counts again (a's claim on it went with the rest) and m8 is new.
        machine.writeLog([line("m1", 1), line("m8", 16)], to: fileA)
        #expect(tokens(await engine.refresh()) == 4 + 1 + 16)
    }

    @Test func aRolloutKeepsItsRunningTotalBetweenReads() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        let rollout = ".codex/sessions/2026/11/30/rollout-a.jsonl"
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T00:00:00Z"),
            LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: .init(input: 100, total: 100), last: .init(input: 10, total: 10)),
        ], to: rollout)
        let engine = engine()
        let codex = machine.path(".codex")
        #expect(await machine.readLedger(engine).usage(account: codex, period: .last7Days).tokenUsage == 10)

        machine.appendLog(LedgerLog.tokenCount(at: "2026-11-30T00:00:03Z", total: .init(input: 150, total: 150), last: .init(input: 999, total: 999)) + "\n", to: rollout)
        let byModel = await engine.refresh().tokenLedger?.usageByModel(account: codex, period: .last7Days)

        #expect(byModel == ["gpt-a": TokenCounts(input: 60, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: 60)])
    }

    @Test func theSchedulerPassesOnTheSnapshotOnceTheFirstReadEnds() async throws {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([line("m1", 1)], to: fileA)
        let engine = engine()
        let seen = SnapshotLog()
        let scheduler = RefreshScheduler(engine: engine, clock: machine.clock, onSnapshot: { seen.append($0) })

        await scheduler.refreshNow()
        _ = await engine.waitForTokenLedger()
        for _ in 0..<200 where seen.last?.tokenLedger == nil { try await Task.sleep(nanoseconds: 10_000_000) }

        #expect(seen.all.contains { $0.isReadingTokenLedger })
        #expect(seen.last.map(tokens) == 1)
    }
}

extension SnapshotLog {
    var last: Snapshot? { all.last }
}
