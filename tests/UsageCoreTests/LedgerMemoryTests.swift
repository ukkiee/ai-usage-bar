import Darwin
import Foundation
import Testing
@testable import UsageCore

/// What the first read costs in memory. A Mac with a month of
/// logs holds many gigabytes, single transcripts hundreds of megabytes: the
/// reader holds a few megabytes of a file at a time, and what it reads and
/// parses from one chunk is let go before the next, so it never piles up.
@Suite(.serialized) struct LedgerMemoryTests {
    /// About 160 MB of counted answers in one transcript, written in batches so
    /// the test itself never holds the file.
    static func writeLargeTranscript(_ folder: String, on machine: FakeMachine) {
        let path = machine.path(folder)
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: nil)
        let handle = FileHandle(forWritingAtPath: path)!
        let text = String(repeating: "y", count: 2000)
        for batch in 0..<40 {
            var chunk = ""
            for index in batch * 1000..<(batch + 1) * 1000 {
                chunk += "{\"type\":\"assistant\",\"sessionId\":\"s\",\"requestId\":\"r\(index)\",\"timestamp\":\"2026-11-30T01:00:00Z\",\"message\":{\"id\":\"m\(index)\",\"model\":\"claude-opus-5-5\",\"content\":[{\"type\":\"text\",\"text\":\"\(text)\"},{\"type\":\"text\",\"text\":\"\(text)\"}],\"usage\":{\"input_tokens\":1,\"output_tokens\":0}}}\n"
            }
            handle.write(Data(chunk.utf8))
        }
        handle.closeFile()
    }

    /// The footprint is the whole process's: the read runs in a process of its
    /// own, so no test running beside it adds to the figures.
    @Test func theFirstReadHoldsAChunkAtATime() async {
        await #expect(processExitsWith: .success) {
            let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))
            LedgerMemoryTests.writeLargeTranscript(".claude/projects/-w/a.jsonl", on: machine)
            let files = LargestReadFiles(base: machine.files)
            var environment = machine.environment
            environment.files = files
            let before = physFootprint()
            let peak = FootprintPeak()

            let ledger = await TokenLedgerReader().update([.claude(machine.path(".claude"))], environment: environment)
            let highest = peak.stop()
            let after = physFootprint()

            #expect(ledger.usage(account: machine.path(".claude"), period: .last7Days).tokenUsage == 40000)
            // The ledger keeps one row and 40,000 duplicate keys, a few MB. The
            // margins stay well under the file's size, so a reader that keeps the
            // file or what it parsed from it fails.
            #expect(after < before + 40 * 1024 * 1024, "footprint after the read: +\((after - min(after, before)) >> 20) MB")
            #expect(highest < before + 100 * 1024 * 1024, "footprint at its highest: +\((highest - min(highest, before)) >> 20) MB")
            #expect(files.largest() <= 4 * 1024 * 1024, "largest read: \(files.largest() >> 20) MB")
        }
    }
}

/// The process's footprint, the figure Activity Monitor shows as Memory.
func physFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

/// Samples the footprint on its own thread until stopped and keeps the highest.
final class FootprintPeak: @unchecked Sendable {
    private let lock = NSLock()
    private var highest: UInt64 = 0
    private var running = true

    init() {
        Thread.detachNewThread { [self] in
            while true {
                let now = physFootprint()
                lock.lock()
                highest = max(highest, now)
                let go = running
                lock.unlock()
                if !go { return }
                usleep(2000)
            }
        }
    }

    func stop() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        running = false
        return max(highest, physFootprint())
    }
}

/// Serves the fake machine's files and keeps the size of the largest read.
final class LargestReadFiles: FileSystem, LogFileReading, @unchecked Sendable {
    let base: RecordingFileSystem
    private let lock = NSLock()
    private var most = 0

    init(base: RecordingFileSystem) { self.base = base }

    func largest() -> Int {
        lock.lock(); defer { lock.unlock() }
        return most
    }

    private func note(_ data: Data) -> Data {
        lock.lock(); most = max(most, data.count); lock.unlock()
        return data
    }

    func fileInfo(atPath path: String) -> LogFileInfo? { base.fileInfo(atPath: path) }
    func openLog(atPath path: String) throws -> any OpenLogFile {
        WatchedLogFile(try base.openLog(atPath: path), afterRead: { [self] _, data in _ = note(data) })
    }

    func contents(atPath path: String) throws -> Data { note(try base.contents(atPath: path)) }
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
