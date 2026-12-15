import Foundation
import Testing
@testable import UsageCore
import UsageAdapters

/// One file is one file to the ledger, whatever paths it is found at, and its
/// share is its own (spec 4.14, AC-18, AC-21, AC-22, AC-23): the same inode at
/// two paths or under another name counts once; a rollout copied within its home
/// and then deleted counts once even when a scan saw both; a file replaced at
/// its path takes out only its own share, so a message another file also holds
/// still counts; with no file identity a file at a known path is another file;
/// and a change of time zone keeps every share with the Account it was first
/// counted for.
@Suite(.timeLimit(.minutes(1))) struct LedgerSameFileTests {
    /// 2026-12-01 12:00 in Seoul, 03:00 in UTC.
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    typealias Usage = LedgerLog.Usage

    var claude: String { machine.path(".claude") }
    var claudeB: String { machine.path(".claude-b") }
    var codex: String { machine.path(".codex") }
    var codexB: String { machine.path(".codex-b") }
    let live = ".codex/sessions/2026/11/30/rollout-2026-11-30T09-00-00-a.jsonl"
    let archived = ".codex/archived_sessions/rollout-2026-11-30T09-00-00-a.jsonl"
    var sources: [LedgerSource] { [.codex(codex, accountID: "acct-main")] }

    func rollout(tokens: Int, creator: String = "acct-main") -> [String] {
        [
            LedgerLog.sessionMeta(creator: creator, at: "2026-11-30T00:00:00Z"),
            LedgerLog.tokenCount(at: "2026-11-30T00:00:02Z", total: Usage(input: tokens, total: tokens), last: Usage(input: tokens, total: tokens)),
        ]
    }

    /// The rollout of `rollout(tokens: 100)` grows by 50.
    func grow(_ folder: String) {
        machine.appendLog(LedgerLog.tokenCount(at: "2026-11-30T00:00:03Z", total: Usage(input: 150, total: 150), last: Usage(input: 50, total: 50)) + "\n", to: folder)
    }

    func tokens(_ ledger: TokenLedger, _ account: String) -> Int {
        ledger.usage(account: account, period: .last7Days).tokenUsage
    }

    func makeFolder(of folder: String) throws {
        try FileManager.default.createDirectory(atPath: (machine.path(folder) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    }

    /// Writes a new file beside the path and renames it over: another file from then on.
    func replaceLog(_ lines: [String], at folder: String) throws {
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: URL(fileURLWithPath: machine.path(folder)), options: .atomic)
    }

    // MARK: One inode, one file

    @Test func aRolloutCopiedThenScannedThenDeletedIsCountedOnce() async throws {
        machine.writeLog(rollout(tokens: 100), to: live)
        let reader = TokenLedgerReader()
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        try makeFolder(of: archived)
        try FileManager.default.copyItem(atPath: machine.path(live), toPath: machine.path(archived))
        _ = await reader.update(sources, environment: machine.environment)
        try FileManager.default.removeItem(atPath: machine.path(live))
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        grow(archived)
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 150)
    }

    @Test func aRolloutRenamedToAnotherNameIsCountedOnce() async {
        machine.writeLog(rollout(tokens: 100), to: live)
        let reader = TokenLedgerReader()
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        let renamed = ".codex/archived_sessions/rollout-renamed.jsonl"
        machine.moveLog(live, to: renamed)
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        grow(renamed)
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 150)
    }

    @Test func aRolloutHardLinkedIntoAnotherFolderIsCountedOnce() async throws {
        machine.writeLog(rollout(tokens: 100), to: live)
        let reader = TokenLedgerReader()
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        try makeFolder(of: archived)
        try FileManager.default.linkItem(atPath: machine.path(live), toPath: machine.path(archived))
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 100)

        grow(archived)
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 150)

        try FileManager.default.removeItem(atPath: machine.path(live))
        #expect(tokens(await reader.update(sources, environment: machine.environment), codex) == 150)
    }

    // MARK: A replaced file's own share

    /// A and B hold the same message; A, which counted it, is replaced. The
    /// message still counts from B, as a ledger read afresh counts it.
    @Test func aTranscriptReplacedAtItsPathLeavesAMessageAnotherFileHoldsCounted() async throws {
        let line = LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T01:00:00Z", input: 100)
        machine.writeLog([line], to: ".claude/projects/-w/a.jsonl")
        machine.writeLog([line], to: ".claude/projects/-w/b.jsonl")
        let reader = TokenLedgerReader()
        let sources: [LedgerSource] = [.claude(claude)]
        #expect(tokens(await reader.update(sources, environment: machine.environment), claude) == 100)

        try replaceLog([LedgerLog.claude(id: "m2", request: "r2", session: "s", at: "2026-11-30T02:00:00Z", input: 7)], at: ".claude/projects/-w/a.jsonl")
        let incremental = tokens(await reader.update(sources, environment: machine.environment), claude)
        let afresh = tokens(await TokenLedgerReader().update(sources, environment: machine.environment), claude)
        #expect(afresh == 107)
        #expect(incremental == afresh)
    }

    /// The same, with A rewritten shorter in place (same inode).
    @Test func aTranscriptRewrittenShorterLeavesAMessageAnotherFileHoldsCounted() async throws {
        let shared = LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T01:00:00Z", input: 100)
        let a = ".claude/projects/-w/a.jsonl"
        machine.writeLog([shared, LedgerLog.claude(id: "m3", request: "r3", session: "s", at: "2026-11-30T01:30:00Z", input: 5)], to: a)
        machine.writeLog([shared], to: ".claude/projects/-w/b.jsonl")
        let reader = TokenLedgerReader()
        let sources: [LedgerSource] = [.claude(claude)]
        #expect(tokens(await reader.update(sources, environment: machine.environment), claude) == 105)

        let inode = try #require(LocalFileSystem().fileInfo(atPath: machine.path(a))?.identity)
        let handle = try #require(FileHandle(forWritingAtPath: machine.path(a)))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((LedgerLog.claude(id: "m2", request: "r2", session: "s", at: "2026-11-30T02:00:00Z", input: 7) + "\n").utf8))
        try handle.close()
        try #require(LocalFileSystem().fileInfo(atPath: machine.path(a))?.identity == inode)

        let incremental = tokens(await reader.update(sources, environment: machine.environment), claude)
        let afresh = tokens(await TokenLedgerReader().update(sources, environment: machine.environment), claude)
        #expect(afresh == 107)
        #expect(incremental == afresh)
    }

    /// With no file identity, the file at a known path may be another one: its
    /// old share comes out and it is read from the start, shorter or longer.
    @Test(arguments: [false, true])
    func aFileWithNoIdentityIsReadAgainFromTheStart(longer: Bool) async throws {
        var environment = machine.environment
        environment.files = NoIdentityFiles(base: machine.files)
        machine.writeLog(rollout(tokens: 100), to: live)
        let reader = TokenLedgerReader()
        #expect(tokens(await reader.update(sources, environment: environment), codex) == 100)

        grow(live)
        #expect(tokens(await reader.update(sources, environment: environment), codex) == 150)

        let padding = longer ? [LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z"), LedgerLog.turnContext(model: "gpt-a", at: "2026-11-30T00:00:01Z")] : []
        try replaceLog(padding + rollout(tokens: 7), at: live)
        #expect(tokens(await reader.update(sources, environment: environment), codex) == 7)
    }

    // MARK: The first owner

    /// No login made the rollout, so it went to the Account whose folder held it;
    /// moved (same inode) into another home, it stays that Account's through a
    /// change of zone and back.
    @Test func aMovedRolloutKeepsItsFirstAccountWhenTheZoneChanges() async {
        let sources: [LedgerSource] = [.codex(codex, accountID: "acct-a"), .codex(codexB, accountID: "acct-b")]
        machine.writeLog(rollout(tokens: 100, creator: "acct-gone"), to: live)
        let reader = TokenLedgerReader()
        let seoul = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(tokens(seoul, codex) == 100)

        let moved = ".codex-b/archived_sessions/rollout-2026-11-30T09-00-00-a.jsonl"
        machine.moveLog(live, to: moved)
        let after = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(tokens(after, codex) == 100)
        #expect(tokens(after, codexB) == 0)

        let utc = await reader.update(sources, environment: machine.environment(timeZone: "UTC"))
        #expect(tokens(utc, codex) == 100)
        #expect(tokens(utc, codexB) == 0)

        let back = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(back == after)

        grow(moved)
        let grown = await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul"))
        #expect(tokens(grown, codex) == 150)
        #expect(tokens(grown, codexB) == 0)
    }

    @Test func aMovedTranscriptKeepsItsFirstAccountWhenTheZoneChanges() async {
        let sources: [LedgerSource] = [.claude(claude), .claude(claudeB)]
        machine.writeLog([LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T01:00:00Z", input: 100)], to: ".claude/projects/-w/a.jsonl")
        let reader = TokenLedgerReader()
        #expect(tokens(await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul")), claude) == 100)

        machine.moveLog(".claude/projects/-w/a.jsonl", to: ".claude-b/projects/-w/a.jsonl")
        #expect(tokens(await reader.update(sources, environment: machine.environment(timeZone: "Asia/Seoul")), claude) == 100)

        let utc = await reader.update(sources, environment: machine.environment(timeZone: "UTC"))
        #expect(tokens(utc, claude) == 100)
        #expect(tokens(utc, claudeB) == 0)
    }
}

/// A file system that cannot tell which file a path holds: no inode, no
/// modification time, every read a whole read.
struct NoIdentityFiles: FileSystem {
    let base: any FileSystem

    func contents(atPath path: String) throws -> Data { try base.contents(atPath: path) }
    func fileExists(atPath path: String) -> Bool { base.fileExists(atPath: path) }
    func isDirectory(atPath path: String) -> Bool { base.isDirectory(atPath: path) }
    func contentsOfDirectory(atPath path: String) throws -> [String] { try base.contentsOfDirectory(atPath: path) }
    func symbolicLinkDestination(atPath path: String) -> String? { base.symbolicLinkDestination(atPath: path) }
    func resolvingSymlinks(inPath path: String) -> String { base.resolvingSymlinks(inPath: path) }
    func createDirectory(atPath path: String) throws { try base.createDirectory(atPath: path) }
    func writeAtomically(_ data: Data, toPath path: String) throws { try base.writeAtomically(data, toPath: path) }
}
