import Darwin
import Foundation
import Testing
@testable import UsageCore

/// The first read of the logs is what the usage chart waits for (AC-23). On a
/// busy Mac, work at utility QoS can be held back behind everything else and
/// kept on the efficiency cores, so the first read runs at the priority of work
/// the user is waiting on. Later reads take only what was appended and run as
/// utility work, whatever the priority of the refresh that asked.
@Suite struct LedgerPriorityTests {
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))

    @Test func theFirstReadRunsAsWorkTheUserWaitsFor() async {
        machine.makeClaudeAccount(".claude")
        machine.writeLog([LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T01:00:00Z", input: 1)], to: ".claude/projects/-w/a.jsonl")
        let files = QoSFiles(base: machine.files)
        var environment = machine.environment
        environment.files = files
        let engine = UsageEngine(environment: environment)

        await engine.refresh()
        let snapshot = await engine.waitForTokenLedger()

        #expect(snapshot.tokenLedger?.usage(account: machine.path(".claude"), period: .last7Days).tokenUsage == 1)
        #expect(files.classes() == [QOS_CLASS_USER_INITIATED])
    }

    @Test(arguments: [TaskPriority.utility, .userInitiated])
    func laterReadsRunAsUtilityWhoeverAsks(caller: TaskPriority) async throws {
        let log = ".claude/projects/-w/a.jsonl"
        machine.makeClaudeAccount(".claude")
        machine.writeLog([LedgerLog.claude(id: "m1", request: "r1", session: "s", at: "2026-11-30T01:00:00Z", input: 1)], to: log)
        let files = QoSFiles(base: machine.files)
        var environment = machine.environment
        environment.files = files
        let engine = UsageEngine(environment: environment)
        await engine.refresh()
        _ = await engine.waitForTokenLedger()
        machine.appendLog(LedgerLog.claude(id: "m2", request: "r2", session: "s", at: "2026-11-30T01:00:00Z", input: 2) + "\n", to: log)

        let snapshot = await Task.detached(priority: caller) {
            await engine.refresh()
            return await engine.waitForTokenLedger()
        }.value

        #expect(snapshot.tokenLedger?.usage(account: machine.path(".claude"), period: .last7Days).tokenUsage == 3)
        #expect(files.classes() == [QOS_CLASS_USER_INITIATED, QOS_CLASS_UTILITY])
    }
}

/// Serves the fake machine's files and keeps the QoS class of the thread each
/// transcript was read on.
final class QoSFiles: FileSystem, LogFileReading, @unchecked Sendable {
    let base: RecordingFileSystem
    private let lock = NSLock()
    private var seen: [qos_class_t] = []

    init(base: RecordingFileSystem) { self.base = base }

    func classes() -> [qos_class_t] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }

    func fileInfo(atPath path: String) -> LogFileInfo? { base.fileInfo(atPath: path) }
    func openLog(atPath path: String) throws -> any OpenLogFile {
        let log = try base.openLog(atPath: path)
        guard path.contains("/projects/") else { return log }
        return WatchedLogFile(log, beforeRead: { [self] _ in
            let current = qos_class_self()
            lock.lock(); seen.append(current); lock.unlock()
        })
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
