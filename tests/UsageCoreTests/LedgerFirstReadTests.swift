import Darwin
import Foundation
import Testing
@testable import UsageCore

/// The first read goes through a month of logs, many gigabytes on a busy machine,
/// in one actor job. It must hold about one file at a time:
/// memory that grows with every file read pushes the Mac into swap and the read
/// takes minutes. And it hands only the lines a counter can use to the JSON parser.
@Suite(.timeLimit(.minutes(1))) struct LedgerFirstReadTests {
    /// A Claude transcript of about `megabytes`, mostly lines with no usage, as
    /// tool results are, and one counted answer.
    static func writeTranscript(_ index: Int, megabytes: Int, on machine: FakeMachine) {
        let filler = "{\"type\":\"user\",\"message\":{\"content\":\"" + String(repeating: "x", count: 4000) + "\"}}"
        var lines = Array(repeating: filler, count: megabytes * 1024 * 1024 / 4096)
        lines.append(LedgerLog.claude(id: "m\(index)", request: "r\(index)", session: "s\(index)", at: "2026-11-30T15:30:00Z", input: 1))
        machine.writeLog(lines, to: ".claude/projects/-w/\(index).jsonl")
    }

    /// The footprint is the whole process's: the read runs in a process of its
    /// own, so no test running beside it adds to the figures.
    @Test func theFirstReadDoesNotKeepTheFilesItHasRead() async {
        await #expect(processExitsWith: .success) {
            let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))
            let count = 40
            for index in 0..<count { LedgerFirstReadTests.writeTranscript(index, megabytes: 2, on: machine) }
            let files = FootprintFiles(base: machine.files)
            var environment = machine.environment
            environment.files = files

            let ledger = await TokenLedgerReader().update([.claude(machine.path(".claude"))], environment: environment)

            #expect(ledger.usage(account: machine.path(".claude"), period: .last7Days).tokenUsage == count)
            // 80 MB read; one file at a time holds a few.
            #expect(files.growth() < 40 * 1024 * 1024)
        }
    }

    @Test func onlyLinesHoldingAMarkerAreHandedOn() {
        let text = "{\"usage\":1}\n\n{\"other\":2}\n{\"token_count\":3}\n{\"usage\":4"
        let (lines, consumed) = LogFiles.completeLines(Data(text.utf8), containingAny: [Data("\"usage\"".utf8), Data("\"token_count\"".utf8)])
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["{\"usage\":1}", "{\"token_count\":3}"])
        #expect(consumed == text.utf8.count - "{\"usage\":4".utf8.count)
    }

    @Test func everyCompleteLineIsHandedOnWithNoMarker() {
        let text = "a\n\nb\nc"
        let (lines, consumed) = LogFiles.completeLines(Data(text.utf8))
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["a", "b"])
        #expect(consumed == 5)
    }
}

/// Serves the fake machine's files and keeps the process's memory footprint at
/// each log read, so a test can see how much the reads before it left behind.
final class FootprintFiles: FileSystem, LogFileReading, @unchecked Sendable {
    let base: RecordingFileSystem
    private let lock = NSLock()
    private var first: UInt64?
    private var highest: UInt64 = 0

    init(base: RecordingFileSystem) { self.base = base }

    /// How far the footprint rose above where it stood at the first read.
    func growth() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        return highest - min(highest, first ?? highest)
    }

    private func note() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return }
        lock.lock(); defer { lock.unlock() }
        if first == nil { first = info.phys_footprint }
        highest = max(highest, info.phys_footprint)
    }

    func fileInfo(atPath path: String) -> LogFileInfo? { base.fileInfo(atPath: path) }
    func openLog(atPath path: String) throws -> any OpenLogFile {
        WatchedLogFile(try base.openLog(atPath: path), beforeRead: { [self] _ in note() })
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
