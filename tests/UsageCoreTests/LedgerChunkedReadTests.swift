import Foundation
import Testing
@testable import UsageCore

/// The reader goes through a log a chunk at a time (spec 4.5). Whatever the
/// chunk size, it hands on the same lines a whole read would: a line cut by a
/// chunk's end is put back together, a last line with no newline waits for the
/// next read, empty lines are skipped, and only lines holding a marker go on.
@Suite struct LedgerChunkedReadTests {
    let machine = FakeMachine(now: iso("2026-12-01T03:00:00Z"))
    let markers = [Data("\"usage\"".utf8), Data("\"token_count\"".utf8)]

    func lines(_ text: String, from offset: UInt64 = 0, chunkSize: Int, markers: [Data]) -> ([String], Int) {
        let path = machine.path("log.jsonl")
        try! Data(text.utf8).write(to: URL(fileURLWithPath: path))
        var found: [String] = []
        let read = LogFiles(files: machine.files).forEachCompleteLine(atPath: path, from: offset, containingAny: markers, chunkSize: chunkSize) {
            found.append(String(decoding: $0, as: UTF8.self))
        }
        #expect(read.reachedEnd)
        return (found, read.consumed)
    }

    func whole(_ text: String, markers: [Data]) -> ([String], Int) {
        let (lines, consumed) = LogFiles.completeLines(Data(text.utf8), containingAny: markers)
        return (lines.map { String(decoding: $0, as: UTF8.self) }, consumed)
    }

    @Test(arguments: [
        "{\"usage\":1}\n\n{\"other\":2}\n{\"token_count\":3}\n{\"usage\":4",
        "\n\n{\"usage\":\"\(String(repeating: "z", count: 40))\"}\n{\"x\":1}\n",
        "{\"a\":\"us\",\"b\":\"age\"}\n{\"usage\":5}\n\n",
        "",
        "no newline at all \"usage\"",
    ])
    func everyChunkSizeHandsOnTheLinesAWholeReadDoes(text: String) {
        for chunkSize in 1...24 {
            #expect(lines(text, chunkSize: chunkSize, markers: markers) == whole(text, markers: markers), "chunk size \(chunkSize)")
            #expect(lines(text, chunkSize: chunkSize, markers: []) == whole(text, markers: []), "chunk size \(chunkSize), no markers")
        }
    }

    @Test func aReadFromAnOffsetCountsFromThere() {
        let text = "{\"usage\":1}\n{\"usage\":2}\n{\"usage\":3"
        let (found, consumed) = lines(text, from: 12, chunkSize: 5, markers: markers)
        #expect(found == ["{\"usage\":2}"])
        #expect(consumed == 12)
    }
}
