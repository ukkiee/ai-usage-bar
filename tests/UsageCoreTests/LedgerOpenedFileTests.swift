import Foundation
import Testing
@testable import UsageCore

/// Each log is counted once (spec 4.5, AC-21): a file renamed while it is read,
/// or another file put at its path, never has its bytes counted as the other's,
/// and a shared folder's sessions go to the Account whose history holds them
/// even when a read of that history fails part way.
@Suite(.serialized) struct LedgerOpenedFileTests {
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    func row(_ tokens: Int) -> String {
        LedgerLog.claude(id: "m\(tokens)", request: "r\(tokens)", session: "s", at: "2026-11-30T01:00:00Z", input: tokens)
    }

    /// Two counted lines, the second starting exactly where the first chunk ends.
    func transcript(_ first: Int, _ second: Int) -> [String] {
        let line = row(first)
        return [line, "{}" + String(repeating: " ", count: LogFiles.chunkSize - line.utf8.count - 4), row(second)]
    }

    func total(_ reader: TokenLedgerReader, _ files: HookedLogFiles) async -> Int {
        var environment = machine.environment
        environment.files = files
        let home = machine.path(".claude")
        return await reader.update([.claude(home)], environment: environment).usage(account: home, period: .last7Days).tokenUsage
    }

    /// The original is renamed and another file put at its path once the
    /// first chunk has been read, or after the path was looked at and before
    /// it is opened.
    @Test(arguments: [true, false])
    func aFileReplacedWhileReadIsCountedOnce(betweenChunks: Bool) async {
        let original = ".claude/projects/w/one.jsonl"
        machine.writeLog(transcript(11, 22), to: original)
        machine.writeLog(transcript(33, 44), to: "replacement")
        let files = HookedLogFiles(base: machine.files)
        var replaced = false
        func replace() {
            guard !replaced else { return }
            replaced = true
            machine.moveLog(original, to: ".claude/projects/w/archive.jsonl")
            machine.moveLog("replacement", to: original)
        }
        if betweenChunks {
            files.afterRead = { path, offset in
                if path == machine.path(original) && offset == 0 { replace() }
            }
        } else {
            files.beforeOpen = { path in
                if path == machine.path(original) { replace() }
            }
        }
        let reader = TokenLedgerReader()

        _ = await total(reader, files)
        let next = await total(reader, files)
        let fresh = await total(TokenLedgerReader(), files)

        #expect(replaced)
        #expect(fresh == 110)
        #expect(next == 110)
    }

    /// A read of the history that fails at its first chunk or its second.
    @Test(arguments: [0, LogFiles.chunkSize])
    func aHistoryReadCutShortHoldsBackTheSharedFolder(failingAt offset: Int) async {
        let home = machine.path(".claude"), peer = machine.path(".claude-peer")
        machine.makeFolder(".claude-peer")
        machine.writeLog([row(22)], to: ".claude/projects/w/one.jsonl")
        machine.symlink(".claude-peer/projects", to: home + "/projects")
        let earlier = LedgerLog.prompt(session: "other", at: "2026-11-30T00:00:00Z")
        machine.writeLog([
            earlier + String(repeating: " ", count: LogFiles.chunkSize - earlier.utf8.count - 1),
            LedgerLog.prompt(session: "s", at: "2026-11-30T00:00:00Z"),
        ], to: ".claude-peer/history.jsonl")
        let files = HookedLogFiles(base: machine.files)
        var failed = false
        files.beforeRead = { path, at in
            if !failed && path == peer + "/history.jsonl" && at == UInt64(offset) {
                failed = true
                throw POSIXError(.EIO)
            }
        }
        var environment = machine.environment
        environment.files = files
        let sources: [LedgerSource] = [.claude(home), .claude(peer)]
        let reader = TokenLedgerReader()

        _ = await reader.update(sources, environment: environment)
        let recovered = await reader.update(sources, environment: environment)
        let fresh = await TokenLedgerReader().update(sources, environment: environment)

        #expect(failed)
        #expect([home, peer].map { fresh.usage(account: $0, period: .last7Days).tokenUsage } == [0, 22])
        #expect([home, peer].map { recovered.usage(account: $0, period: .last7Days).tokenUsage } == [0, 22])
    }
}

/// Serves the fake machine's files and runs `beforeOpen` ahead of each log
/// opened, `beforeRead` ahead of each read and `afterRead` after it, so a
/// test can move files or fail a read at a chosen point.
final class HookedLogFiles: FileSystem, LogFileReading, @unchecked Sendable {
    let base: RecordingFileSystem
    var beforeOpen: (String) -> Void = { _ in }
    var beforeRead: (String, UInt64) throws -> Void = { _, _ in }
    var afterRead: (String, UInt64) -> Void = { _, _ in }

    init(base: RecordingFileSystem) { self.base = base }

    func fileInfo(atPath path: String) -> LogFileInfo? { base.fileInfo(atPath: path) }
    func openLog(atPath path: String) throws -> any OpenLogFile {
        beforeOpen(path)
        return WatchedLogFile(try base.openLog(atPath: path), beforeRead: { [self] in try beforeRead(path, $0) },
                              afterRead: { [self] offset, _ in afterRead(path, offset) })
    }

    func contents(atPath path: String) throws -> Data { try base.contents(atPath: path) }
    func fileExists(atPath path: String) -> Bool { base.fileExists(atPath: path) }
    func isDirectory(atPath path: String) -> Bool { base.isDirectory(atPath: path) }
    func contentsOfDirectory(atPath path: String) throws -> [String] { try base.contentsOfDirectory(atPath: path) }
    func symbolicLinkDestination(atPath path: String) -> String? { base.symbolicLinkDestination(atPath: path) }
    func presence(atPath path: String) -> PathPresence { base.presence(atPath: path) }
    func rename(atPath path: String, toPath destination: String) throws { try base.rename(atPath: path, toPath: destination) }
    func resolvingSymlinks(inPath path: String) -> String { base.resolvingSymlinks(inPath: path) }
    func createDirectory(atPath path: String) throws { try base.createDirectory(atPath: path) }
    func writeAtomically(_ data: Data, toPath path: String) throws { try base.writeAtomically(data, toPath: path) }
    func isExecutableFile(atPath path: String) -> Bool { base.isExecutableFile(atPath: path) }
    func lockExisting(atPath path: String, timeout: TimeInterval) throws -> (any HeldLock)? { try base.lockExisting(atPath: path, timeout: timeout) }
    func lockCreating(atPath path: String) throws -> (any HeldLock)? { try base.lockCreating(atPath: path) }
}
