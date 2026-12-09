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

    // MARK: A deleted log file (spec 4.9, native-menubar 4.14)

    let both = ".claude/projects/-w/a-both.jsonl"
    /// The deleted file's lines: session "m" is `.claude`'s, session "s" is `.claude-sub`'s.
    let claudeLine = LedgerLog.claude(id: "b1", request: "rb1", session: "m", at: "2026-11-30T01:10:00Z", input: 1000)
    let subLine = LedgerLog.claude(id: "b2", request: "rb2", session: "s", at: "2026-11-30T01:10:00Z", input: 2000)

    /// The ledger read afresh with the deleted file holding only what the
    /// Accounts left counted from it: the file stays deleted, so its share
    /// stays as first counted, and only the removed Account's part leaves.
    func afresh(_ sources: [LedgerSource], deletedFileKeeps lines: [String]) async -> TokenLedger {
        machine.writeLog(lines, to: both)
        defer { try! FileManager.default.removeItem(atPath: machine.path(both)) }
        return await afresh(sources)
    }

    @Test func aDeletedFileLosesOnlyTheRemovedAccountsShare() async throws {
        machine.writeLog([claudeLine, subLine], to: both)
        let reader = TokenLedgerReader()
        let before = await reader.update(everyone, environment: machine.environment)
        #expect(tokens(before, claude) == 1001)
        #expect(tokens(before, sub) == 2010)

        try FileManager.default.removeItem(atPath: machine.path(both))
        await reader.forget(sub)
        let after = await reader.update(without(sub), environment: machine.environment)

        #expect(after == (await afresh(without(sub), deletedFileKeeps: [claudeLine])))
        // .claude keeps its 1000 from the deleted file; .claude-sub's 2000 there leaves.
        #expect(tokens(after, claude) == 1011)
        #expect(tokens(after, sub) == 0)
        #expect(tokens(after, work) == 100)

        // Made again at the same home, it gets none of the deleted file's old share.
        machine.writeLog([LedgerLog.prompt(session: "s5", at: "2026-11-30T01:59:00Z")], to: ".claude-sub/history.jsonl")
        machine.writeLog([LedgerLog.claude(id: "s5", request: "r7", session: "s5", at: "2026-11-30T02:00:00Z", input: 7)], to: ".claude/projects/-w/again.jsonl")
        let again = await reader.update(everyone, environment: machine.environment)
        #expect(again == (await afresh(everyone, deletedFileKeeps: [claudeLine])))
        #expect(tokens(again, sub) == 7)
        #expect(tokens(again, claude) == 1011)
    }

    /// A message the deleted file counted for the removed Account is counted by
    /// the file on disk that also holds it; one it counted for an Account left
    /// stays counted there only, as in a ledger read afresh.
    @Test func aDeletedFileHandsOnlyTheRemovedAccountsMessagesToAnotherFileHoldingThem() async throws {
        machine.writeLog([claudeLine, subLine], to: both)
        // Sorted after the deleted file, so it is the second to meet both messages.
        machine.writeLog([claudeLine, subLine], to: ".claude/projects/-w/z-copy.jsonl")
        let reader = TokenLedgerReader()
        let before = await reader.update(everyone, environment: machine.environment)
        #expect(tokens(before, claude) == 1001)
        #expect(tokens(before, sub) == 2010)

        try FileManager.default.removeItem(atPath: machine.path(both))
        await reader.forget(sub)
        let after = await reader.update(without(sub), environment: machine.environment)

        #expect(after == (await afresh(without(sub), deletedFileKeeps: [claudeLine])))
        // b1 once (kept by the deleted file), b2 once (now counted by z-copy for the folder owner).
        #expect(tokens(after, claude) == 3011)
        #expect(tokens(after, sub) == 0)
    }

    /// A file out of reach when the Account was removed lost only that
    /// Account's share; found again, it is read anew with the Accounts left.
    @Test func aFileOutOfReachAtTheRemovalIsReadAnewWhenItComesBack() async throws {
        machine.writeLog([claudeLine, subLine], to: both)
        let reader = TokenLedgerReader()
        _ = await reader.update(everyone, environment: machine.environment)

        let away = machine.root + "/away.jsonl"
        try FileManager.default.moveItem(atPath: machine.path(both), toPath: away)
        await reader.forget(sub)
        let meanwhile = await reader.update(without(sub), environment: machine.environment)
        #expect(tokens(meanwhile, claude) == 1011)

        // The same file (same inode) back at its path.
        try FileManager.default.moveItem(atPath: away, toPath: machine.path(both))
        let back = await reader.update(without(sub), environment: machine.environment)
        #expect(back == (await afresh(without(sub))))
        #expect(tokens(back, claude) == 3011)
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

    /// Measured on 2026-12-08: an Account removed while the first read of the
    /// logs still ran (about 45 seconds after the app started), then made again
    /// under the same name. Its login ended 21 seconds later, and the new
    /// Account showed only once the read ended. It is found as its login ends,
    /// and once the read ends the ledger is the one read afresh. The Account
    /// here shares `.claude/projects`, so its old share would stay with it if
    /// the removal were not taken out after the read.
    // Given by hand: the hold is in the first read of the logs, a detached task
    // where HoldsAThread.check does not see this test.
    @Test(.holdsAThread) func aRemovalDuringTheFirstReadLetsTheAccountMadeAgainBeFoundAtOnce() async throws {
        let cli = FakeSignOutCLI(machine)
        cli.install()
        let hold = FirstReadHold()
        let files = HookedLogFiles(base: machine.files)
        // The hold comes once the first read has counted the old session "s"
        // for the Account: every history is read before any transcript.
        files.afterRead = { path, _ in if path.hasSuffix("/-w/sub.jsonl") { hold.pass() } }
        var environment = machine.environment
        environment.files = files
        defer { hold.release() }
        let engine = UsageEngine(environment: environment)
        await engine.refresh()
        try await machine.waitUntil("the first read counted the Account's shared transcript") { hold.isHolding }

        let account = try #require(await engine.snapshot.accounts.first { $0.id == sub })
        #expect(await AccountRemoval(environment: environment).remove(account, trasher: FakeTrash(bin: machine.root + "/Trash")) == .removed)
        let removal = Task { await engine.accountRemoved(sub) }
        let listed = Box<Bool>()
        Task {
            for _ in 0..<2000 {
                if await !engine.snapshot.accounts.contains(where: { $0.id == sub }) { return listed.set(true) }
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        try await machine.waitUntil("the removal's discovery left the Account out") { listed.value == true }
        machine.makeClaudeAccount(".claude-sub")
        machine.symlink(".claude-sub/projects", to: machine.path(".claude/projects"))
        machine.writeLog([LedgerLog.prompt(session: "s2", at: "2026-11-30T01:59:00Z")], to: ".claude-sub/history.jsonl")
        machine.writeLog([LedgerLog.claude(id: "s2", request: "r5", session: "s2", at: "2026-11-30T02:00:00Z", input: 20)], to: ".claude/projects/-w/again.jsonl")

        let found = Box<Snapshot>()
        let rediscovery = Task { found.set(await engine.rediscover(reading: sub)) }
        let foundWhileHeld = await within(seconds: 10) { found.value != nil }
        hold.release()
        await rediscovery.value
        let after = try #require(await removal.value.tokenLedger)

        #expect(foundWhileHeld)
        #expect(found.value?.accounts.contains { $0.id == sub } == true)
        #expect(after == (await machine.readLedger(UsageEngine(environment: machine.environment))))
        // The old session "s" is in no history now, so it goes to the folder's owner.
        #expect(tokens(after, sub) == 20)
        #expect(tokens(after, claude) == 11)
        #expect(tokens(after, work) == 100)
    }

    /// Up to `seconds` of real time for `condition`, without failing the test.
    func within(seconds: Int, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<(seconds * 100) where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        return condition()
    }
}

/// Holds the first read of the logs until `release`, as a month of logs holds
/// it for about a minute on a busy Mac.
final class FirstReadHold: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var held = false
    private var reached = false

    var isHolding: Bool { lock.withLock { held } }

    /// The first call waits until `release`; later ones pass.
    func pass() {
        let first = lock.withLock { () -> Bool in
            guard !reached else { return false }
            reached = true
            held = true
            return true
        }
        guard first else { return }
        HoldsAThread.check()
        gate.wait()
    }

    func release() {
        lock.withLock { held = false }
        gate.signal()
    }
}
