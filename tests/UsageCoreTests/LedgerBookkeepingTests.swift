import Foundation
import Testing
@testable import UsageCore

/// What the reader keeps to tell lines and files apart stays bounded while the
/// app runs for months: duplicate keys go with their date when it leaves the
/// ledger, and a file the logs no longer hold is forgotten once it adds nothing kept.
@Suite(.timeLimit(.minutes(1))) struct LedgerBookkeepingTests {
    /// 2026-12-01 12:00 in Seoul. Every line below is on 2026-11-30 Seoul time.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    var claude: String { machine.path(".claude") }

    func line(_ id: String) -> String {
        LedgerLog.claude(id: id, request: "r-" + id, session: "s", at: "2026-11-30T01:00:00Z", input: 1)
    }

    @Test func duplicateKeysAndGoneFilesLeaveWithTheirDates() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([line("m1"), line("m2")], to: ".claude/projects/-w/a.jsonl")
        machine.writeLog([line("m2"), line("m3")], to: ".claude/projects/-w/b.jsonl")
        let reader = TokenLedgerReader()
        let first = await reader.update([.claude(claude)], environment: machine.environment)
        #expect(first.usage(account: claude, period: .last7Days).tokenUsage == 3)
        #expect(await reader.bookkeeping() == .init(keys: 3, claimedKeys: 3, files: 2))

        // Gone while its date is still kept: its tokens and keys stay.
        try? FileManager.default.removeItem(atPath: machine.path(".claude/projects/-w/b.jsonl"))
        let gone = await reader.update([.claude(claude)], environment: machine.environment)
        #expect(gone.usage(account: claude, period: .last7Days).tokenUsage == 3)
        #expect(await reader.bookkeeping() == .init(keys: 3, claimedKeys: 3, files: 2))

        // 11-30 leaves the 31 kept dates on 12-31.
        machine.clock.set(iso("2026-12-31T03:00:00Z"))
        try? FileManager.default.removeItem(atPath: machine.path(".claude/projects/-w/a.jsonl"))
        let later = await reader.update([.claude(claude)], environment: machine.environment)
        #expect(later.rows.isEmpty)
        #expect(await reader.bookkeeping() == .init(keys: 0, claimedKeys: 0, files: 0))
    }

    @Test func aMovedFileLeavesNoStateBehind() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([line("m1")], to: ".claude/projects/-w/a.jsonl")
        let reader = TokenLedgerReader()
        _ = await reader.update([.claude(claude)], environment: machine.environment)
        machine.moveLog(".claude/projects/-w/a.jsonl", to: ".claude/projects/-x/a.jsonl")
        _ = await reader.update([.claude(claude)], environment: machine.environment)
        #expect(await reader.bookkeeping().files == 1)
    }
}
