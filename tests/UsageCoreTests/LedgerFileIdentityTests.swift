import Foundation
import Testing
@testable import UsageCore

/// Which file a path holds decides whose share is in the ledger (spec 4.14,
/// AC-21, AC-22, AC-23): another file at the same path takes the old one's
/// share out and is read from the start; a file gone from its path and found
/// under the same name in the same home's log folders is counted once; a file
/// found nowhere was deleted and its share stays, in the dates of the zone in
/// use, until those dates leave the ledger.
@Suite(.timeLimit(.minutes(1))) struct LedgerFileIdentityTests {
    /// 2026-12-01 12:00 in Seoul, 03:00 in UTC.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    typealias Usage = LedgerLog.Usage

    var claude: String { machine.path(".claude") }
    var codex: String { machine.path(".codex") }
    let live = ".codex/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl"
    let archived = ".codex/archived_sessions/rollout-2026-11-30T09-00-00-a.jsonl"

    func rollout(tokens: Int) -> [String] {
        [
            LedgerLog.sessionMeta(creator: "acct-main", at: "2026-11-30T00:00:00Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: tokens, total: tokens), last: Usage(input: tokens, total: tokens)),
        ]
    }

    /// Writes a new file beside `folder` and renames it over, as an editor's or a
    /// tool's atomic save does: the path holds another file from then on.
    func replaceLog(_ lines: [String], at folder: String) {
        try! Data(lines.map { $0 + "\n" }.joined().utf8).write(to: URL(fileURLWithPath: machine.path(folder)), options: .atomic)
    }

    /// Copies a log to `to` as a new file, then deletes the original.
    func copyThenDelete(_ from: String, to: String) {
        let target = machine.path(to)
        try! FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! Data(contentsOf: URL(fileURLWithPath: machine.path(from))).write(to: URL(fileURLWithPath: target))
        try! FileManager.default.removeItem(atPath: machine.path(from))
    }

    func tokens(_ ledger: TokenLedger, _ account: String) -> Int {
        ledger.usage(account: account, period: .last7Days).tokenUsage
    }

    @Test func aRolloutReplacedAtItsPathByAShorterFileCountsOnlyTheNewFile() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog(rollout(tokens: 100), to: live)
        let reader = TokenLedgerReader()
        let first = await reader.update([.codex(codex, accountID: "acct-main")], environment: machine.environment)
        #expect(tokens(first, codex) == 100)

        replaceLog(rollout(tokens: 7), at: live)
        let replaced = await reader.update([.codex(codex, accountID: "acct-main")], environment: machine.environment)
        #expect(tokens(replaced, codex) == 7)
    }

    /// A replacement longer than where reading stopped is still another file:
    /// reading on from the old offset would keep the old share and skip the new.
    @Test func aRolloutReplacedAtItsPathByALongerFileCountsOnlyTheNewFile() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog(rollout(tokens: 100), to: live)
        let reader = TokenLedgerReader()
        #expect(tokens(await reader.update([.codex(codex, accountID: "acct-main")], environment: machine.environment), codex) == 100)

        replaceLog([LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z")] + rollout(tokens: 7), at: live)
        #expect(tokens(await reader.update([.codex(codex, accountID: "acct-main")], environment: machine.environment), codex) == 7)
    }

    /// The new file repeats a message the old one counted: the old file's claim on
    /// it is let go before the new file is read, so the message counts once, as 7.
    @Test func aTranscriptReplacedAtItsPathCountsItsMessagesOnceFromTheNewFile() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T01:00:00Z", input: 100)], to: ".claude/projects/-w/a.jsonl")
        let reader = TokenLedgerReader()
        #expect(tokens(await reader.update([.claude(claude)], environment: machine.environment), claude) == 100)

        replaceLog([LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T01:00:00Z", input: 7)], at: ".claude/projects/-w/a.jsonl")
        #expect(tokens(await reader.update([.claude(claude)], environment: machine.environment), claude) == 7)
    }

    @Test func aRolloutCopiedToTheArchiveThenDeletedIsCountedOnce() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.writeLog(rollout(tokens: 100), to: live)
        let reader = TokenLedgerReader()
        let sources: [LedgerSource] = [.codex(codex, accountID: "acct-main")]
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        copyThenDelete(live, to: archived)
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        machine.appendLog(LedgerLog.tokenCount(at: "2026-11-30T00:00:03Z", total: Usage(input: 150, total: 150), last: Usage(input: 50, total: 50)) + "\n", to: archived)
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 150)

        copyThenDelete(archived, to: live)
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 150)
    }

    /// Only the same home's log folders hold a moved file: a rollout of the same
    /// name turning up in another home's folder is that home's own, and the
    /// deleted one's share stays with the first home.
    @Test func aSameNamedRolloutInAnotherHomeIsNotTheDeletedOne() async {
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.makeCodexAccount(".codex-b", accountID: "acct-b")
        machine.writeLog(rollout(tokens: 100), to: live)
        let codexB = machine.path(".codex-b")
        let sources: [LedgerSource] = [.codex(codex, accountID: "acct-main"), .codex(codexB, accountID: "acct-b")]
        let reader = TokenLedgerReader()
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        copyThenDelete(live, to: ".codex-b/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl")
        let after = await reader.update(sources, environment: machine.environment)
        #expect(tokens(after, codex) + tokens(after, codexB) == 200)
    }

    /// 2026-11-30 15:30 UTC: 12-01 00:30 in Seoul, still 11-30 in UTC.
    @Test func aDeletedFilesTokensFollowTheZoneUntilTheirDateLeaves() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T15:30:00Z", input: 1)], to: ".claude/projects/-w/a.jsonl")
        let reader = TokenLedgerReader()
        let sources: [LedgerSource] = [.claude(claude)]
        let seoul = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(seoul.usage(account: claude, period: .today).tokenUsage == 1)

        try! FileManager.default.removeItem(atPath: machine.path(".claude/projects/-w/a.jsonl"))
        let deleted = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(deleted.usage(account: claude, period: .today).tokenUsage == 1)

        let utc = await reader.update(sources, environment: machine.environment(timeZone: "UTC"))
        #expect(utc.days(account: claude) == [LedgerDay(year: 2026, month: 11, day: 30)])
        #expect(utc.usage(account: claude, period: .today).tokenUsage == 0)
        #expect(utc.usage(account: claude, period: .last7Days).tokenUsage == 1)

        let back = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(back.days(account: claude) == [LedgerDay(year: 2026, month: 12, day: 1)])
        #expect(back.usage(account: claude, period: .today).tokenUsage == 1)

        // 11-30 leaves the 31 kept dates in UTC on 12-31.
        machine.clock.set(iso("2026-12-31T03:00:00Z"))
        let expired = await reader.update(sources, environment: machine.environment(timeZone: "UTC"))
        #expect(expired.rows.isEmpty)
        #expect(await reader.bookkeeping() == .init(keys: 0, claimedKeys: 0, files: 0))
    }
}
