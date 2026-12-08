import Foundation
import Testing
@testable import UsageCore

/// A removed Account's tokens leave the ledger at once (app-login spec 4.9,
/// AC-9): right after the removal the ledger is the one read afresh with the
/// Accounts left, on the same log files and time zone. An Account left out for
/// a while (a folder it could not read) is no removal: its share stays.
@Suite struct LedgerRemovedAccountTests {
    /// 2026-12-01 12:00 in Seoul. Every line below is on 2026-11-30 Seoul time.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    var claude: String { machine.path(".claude") }
    /// Shares `.claude/projects` through a link; its history tells its sessions apart.
    var sub: String { machine.path(".claude-sub") }
    /// Keeps its transcripts in a folder of its own.
    var work: String { machine.path(".claude-work") }

    init() {
        machine.makeClaudeAccount(".claude")
        machine.makeClaudeAccount(".claude-sub")
        machine.makeClaudeAccount(".claude-work")
        machine.symlink(".claude-sub/projects", to: machine.path(".claude/projects"))
        machine.writeLog([LedgerLog.prompt(session: "m", at: "2026-11-30T00:59:00Z")], to: ".claude/history.jsonl")
        machine.writeLog([LedgerLog.prompt(session: "s", at: "2026-11-30T00:59:00Z")], to: ".claude-sub/history.jsonl")
        machine.writeLog([LedgerLog.prompt(session: "w", at: "2026-11-30T00:59:00Z")], to: ".claude-work/history.jsonl")
        machine.writeLog([LedgerLog.claude(id: "m1", request: "r1", session: "m", at: "2026-11-30T01:00:00Z", input: 1)], to: ".claude/projects/-w/main.jsonl")
        machine.writeLog([LedgerLog.claude(id: "s1", request: "r2", session: "s", at: "2026-11-30T01:00:00Z", input: 10)], to: ".claude/projects/-w/sub.jsonl")
        machine.writeLog([LedgerLog.claude(id: "w1", request: "r3", session: "w", at: "2026-11-30T01:00:00Z", input: 100)], to: ".claude-work/projects/-w/work.jsonl")
    }

    var everyone: [LedgerSource] { [.claude(claude), .claude(sub), .claude(work)] }

    func without(_ home: String, _ sources: [LedgerSource]? = nil) -> [LedgerSource] {
        (sources ?? everyone).filter { $0.home != home }
    }

    /// The ledger a reader that never saw the removed Account reads.
    func afresh(_ sources: [LedgerSource]) async -> TokenLedger {
        await TokenLedgerReader().update(sources, environment: machine.environment)
    }

    func tokens(_ ledger: TokenLedger, _ home: String) -> Int {
        ledger.usage(account: home, period: .last7Days).tokenUsage
    }

    @Test func aRemovedAccountsSharedTranscriptsGoToTheFolderOwnerAsInALedgerReadAfresh() async {
        let reader = TokenLedgerReader()
        let before = await reader.update(everyone, environment: machine.environment)
        #expect(tokens(before, claude) == 1)
        #expect(tokens(before, sub) == 10)

        await reader.forget(sub)
        let after = await reader.update(without(sub), environment: machine.environment)

        #expect(after == (await afresh(without(sub))))
        #expect(tokens(after, claude) == 11)
        #expect(tokens(after, sub) == 0)
        #expect(tokens(after, work) == 100)
    }

    /// The Trash stand-in: the folder leaves the home, as a removal moves it.
    func trash(_ folder: String) throws {
        let bin = machine.root + "/Trash"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: machine.path(folder), toPath: bin + "/" + folder)
    }

    @Test func aRemovedAccountsOwnTranscriptsLeaveAndOneMadeAgainAtItsHomeStartsFromZero() async throws {
        let reader = TokenLedgerReader()
        _ = await reader.update(everyone, environment: machine.environment)

        try trash(".claude-work")
        await reader.forget(work)
        let after = await reader.update(without(work), environment: machine.environment)
        #expect(after == (await afresh(without(work))))
        #expect(tokens(after, work) == 0)
        #expect(tokens(after, claude) == 1)

        // Made again under the same name: its transcripts are its own, none of the old ones.
        machine.makeClaudeAccount(".claude-work")
        machine.writeLog([LedgerLog.prompt(session: "w2", at: "2026-11-30T01:59:00Z")], to: ".claude-work/history.jsonl")
        machine.writeLog([LedgerLog.claude(id: "w2", request: "r4", session: "w2", at: "2026-11-30T02:00:00Z", input: 5)], to: ".claude-work/projects/-w/again.jsonl")
        let again = await reader.update(everyone, environment: machine.environment)
        #expect(again == (await afresh(everyone)))
        #expect(tokens(again, work) == 5)
    }

    @Test func anAccountMadeAgainOnASharedFolderGetsOnlyTheSessionsItsNewHistoryHolds() async throws {
        let reader = TokenLedgerReader()
        _ = await reader.update(everyone, environment: machine.environment)

        try trash(".claude-sub")
        await reader.forget(sub)
        _ = await reader.update(without(sub), environment: machine.environment)

        // Its new history is longer than the old one, and its first prompt is
        // for the new session: read from where the old one stopped, it would be missed.
        machine.makeClaudeAccount(".claude-sub")
        machine.symlink(".claude-sub/projects", to: machine.path(".claude/projects"))
        machine.writeLog([
            LedgerLog.prompt(session: "s2", at: "2026-11-30T01:59:00Z"),
            LedgerLog.prompt(session: "s3", at: "2026-11-30T02:59:00Z"),
        ], to: ".claude-sub/history.jsonl")
        machine.writeLog([LedgerLog.claude(id: "s2", request: "r5", session: "s2", at: "2026-11-30T02:00:00Z", input: 20)], to: ".claude/projects/-w/again.jsonl")
        // The old session goes on from `.claude`: no history holds it now, the old one's prompts included.
        machine.appendLog(LedgerLog.claude(id: "s4", request: "r6", session: "s", at: "2026-11-30T03:00:00Z", input: 300) + "\n", to: ".claude/projects/-w/sub.jsonl")
        let again = await reader.update(everyone, environment: machine.environment)

        #expect(again == (await afresh(everyone)))
        // The old session "s" is in no history now, so it stays with the folder's owner.
        #expect(tokens(again, sub) == 20)
        #expect(tokens(again, claude) == 311)
    }

    @Test func anAccountLeftOutForAWhileKeepsItsShare() async {
        let reader = TokenLedgerReader()
        _ = await reader.update(everyone, environment: machine.environment)

        // Not removed: an update without them (folders it could not read) keeps what they counted.
        let meanwhile = await reader.update(without(work, without(sub)), environment: machine.environment)
        #expect(tokens(meanwhile, sub) == 10)
        #expect(tokens(meanwhile, work) == 100)
        #expect(tokens(meanwhile, claude) == 1)

        let back = await reader.update(everyone, environment: machine.environment)
        #expect(back == (await afresh(everyone)))
    }

    @Test func aRemovedCodexAccountsRolloutsGoToTheFolderOwnerAsInALedgerReadAfresh() async {
        typealias Usage = LedgerLog.Usage
        let codex = machine.path(".codex")
        let other = machine.path(".codex-b")
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.makeCodexAccount(".codex-b", accountID: "acct-b")
        func rollout(_ creator: String, _ total: Int) -> [String] {
            [
                LedgerLog.sessionMeta(creator: creator, at: "2026-11-30T00:00:00Z"),
                LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z"),
                LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: total, total: total), last: Usage(input: total, total: total)),
            ]
        }
        // .codex-b's login made a rollout that sits in .codex's own folder, and one in its own.
        machine.writeLog(rollout("acct-main", 1000), to: ".codex/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl")
        machine.writeLog(rollout("acct-b", 200), to: ".codex/sessions/2026/11/30/rollout-2026-11-30T09-00-00-b.jsonl")
        machine.writeLog(rollout("acct-b", 30), to: ".codex-b/sessions/2026/11/30/rollout-2026-11-30T09-00-00-c.jsonl")
        let both: [LedgerSource] = [.codex(codex, accountID: "acct-main"), .codex(other, accountID: "acct-b")]
        let reader = TokenLedgerReader()
        let before = await reader.update(both, environment: machine.environment)
        #expect(tokens(before, codex) == 1000)
        #expect(tokens(before, other) == 230)

        await reader.forget(other)
        let after = await reader.update(without(other, both), environment: machine.environment)

        #expect(after == (await afresh(without(other, both))))
        #expect(tokens(after, codex) == 1200)
        #expect(tokens(after, other) == 0)
    }

    @Test func aRolloutTheRemovedCodexAccountStartedCountsLaterTokensForTheFolderOwner() async {
        typealias Usage = LedgerLog.Usage
        let codex = machine.path(".codex")
        let other = machine.path(".codex-b")
        machine.makeCodexAccount(".codex", accountID: "acct-main")
        machine.makeCodexAccount(".codex-b", accountID: "acct-b")
        let path = ".codex/sessions/2026/11/30/rollout-2026-11-30T09-00-00-b.jsonl"
        // Started by .codex-b's login, no tokens yet.
        machine.writeLog([
            LedgerLog.sessionMeta(creator: "acct-b", at: "2026-11-30T00:00:00Z"),
            LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z"),
        ], to: path)
        let both: [LedgerSource] = [.codex(codex, accountID: "acct-main"), .codex(other, accountID: "acct-b")]
        let reader = TokenLedgerReader()
        _ = await reader.update(both, environment: machine.environment)

        await reader.forget(other)
        _ = await reader.update(without(other, both), environment: machine.environment)
        machine.appendLog(LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: 40, total: 40), last: Usage(input: 40, total: 40)) + "\n", to: path)
        let after = await reader.update(without(other, both), environment: machine.environment)

        #expect(after == (await afresh(without(other, both))))
        #expect(tokens(after, codex) == 40)
        #expect(tokens(after, other) == 0)
    }

    @Test func theEngineTakesARemovedAccountOutOfTheLedgerAsTheRemovalEnds() async throws {
        let cli = FakeSignOutCLI(machine)
        cli.install()
        let engine = UsageEngine(environment: machine.environment)
        #expect(tokens(await machine.readLedger(engine), sub) == 10)
        let account = try #require(await engine.snapshot.accounts.first { $0.id == sub })
        let result = await AccountRemoval(environment: machine.environment).remove(account, trasher: FakeTrash(bin: machine.root + "/Trash"))
        #expect(result == .removed)

        let after = try #require(await engine.accountRemoved(sub).tokenLedger)

        #expect(after == (await machine.readLedger(UsageEngine(environment: machine.environment))))
        #expect(tokens(after, claude) == 11)
        #expect(tokens(after, sub) == 0)
    }
}
