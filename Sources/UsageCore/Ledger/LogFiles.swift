import Foundation

/// What one look at a log file tells: one `stat`, since a refresh looks at
/// every log file and most have not changed.
struct LogFileInfo: Equatable, Sendable {
    var size: UInt64
    /// nil when the file system cannot say.
    var modified: Date?
    /// The same through a rename and at every hard link, so a log moved to
    /// another folder (Codex archiving a rollout) or linked there is known as
    /// the file already read. nil when the file system cannot say.
    var identity: LogFileIdentity?
}

/// A file's device and inode numbers.
struct LogFileIdentity: Hashable, Sendable {
    var device: UInt64
    var inode: UInt64
}

/// What the ledger needs from the file system beyond `FileSystem`: sizes, dates,
/// identities and reads from an offset, so a refresh reads only what was appended.
protocol LogFileReading: Sendable {
    /// nil when there is no file at `path`.
    func fileInfo(atPath path: String) -> LogFileInfo?
    /// The file at `path`, opened once. Its reads stay with that file even when
    /// it is renamed or another file takes the path while it is read.
    func openLog(atPath path: String) throws -> any OpenLogFile
}

/// One log file, opened.
protocol OpenLogFile: AnyObject {
    /// The opened file's own identity, which is not the one a look at its path
    /// found earlier when another file has taken the path since. nil when the
    /// file system cannot say.
    var identity: LogFileIdentity? { get }
    /// At most `count` bytes from `offset`; fewer only at the end of the file.
    func read(from offset: UInt64, upTo count: Int) throws -> Data
}

extension LocalFileSystem: LogFileReading {
    func fileInfo(atPath path: String) -> LogFileInfo? {
        var status = stat()
        guard stat(path, &status) == 0 else { return nil }
        let modified = status.st_mtimespec
        return LogFileInfo(
            size: UInt64(max(0, status.st_size)),
            modified: Date(timeIntervalSince1970: Double(modified.tv_sec) + Double(modified.tv_nsec) / 1_000_000_000),
            identity: LogFileIdentity(status)
        )
    }

    func openLog(atPath path: String) throws -> any OpenLogFile {
        try LocalLogFile(path: path)
    }
}

extension LogFileIdentity {
    init(_ status: stat) {
        self.init(device: UInt64(UInt32(bitPattern: status.st_dev)), inode: UInt64(status.st_ino))
    }
}

/// A log file held open, its identity taken from the open descriptor.
final class LocalLogFile: OpenLogFile {
    private let handle: FileHandle
    let identity: LogFileIdentity?

    init(path: String) throws {
        handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        var status = stat()
        identity = fstat(handle.fileDescriptor, &status) == 0 ? LogFileIdentity(status) : nil
    }

    deinit { try? handle.close() }

    func read(from offset: UInt64, upTo count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: count) ?? Data()
    }
}

/// Log access over any `FileSystem`. One that cannot read from an offset is read
/// whole and cut, which gives the same bytes, only slower.
struct LogFiles {
    let files: any FileSystem

    func info(atPath path: String) -> LogFileInfo? {
        if let reading = files as? any LogFileReading { return reading.fileInfo(atPath: path) }
        return (try? files.contents(atPath: path)).map { LogFileInfo(size: UInt64($0.count), modified: nil, identity: nil) }
    }

    /// How much of a log is held at once. Transcripts run to hundreds of
    /// megabytes, and a buffer that big, once freed, stays in the app's
    /// footprint; one this size is reused from chunk to chunk.
    static let chunkSize = 4 * 1024 * 1024

    /// How far a read of a log's lines got.
    struct LineRead: Equatable {
        /// How many bytes the complete lines handed on take.
        var consumed: Int
        /// false when a read failed, or the file could not be opened or was not
        /// the one asked for: lines after `consumed` may be missing, not just unwritten.
        var reachedEnd: Bool
    }

    /// Hands each complete line from `offset` on that holds any of `markers`
    /// to `body`, reading at most `chunkSize` bytes at a time (plus a line
    /// longer than that). The file is opened once, so every chunk comes from
    /// one file even when another takes the path meanwhile. With `identity`
    /// it reads nothing unless the file opened is that one: a file found at the
    /// path a moment ago may since have moved, and its state must not go on
    /// with another file's bytes. A read that fails ends it there: the lines
    /// handed on so far are counted and the rest is read next time from where
    /// they end.
    func forEachCompleteLine(atPath path: String, from offset: UInt64, of identity: LogFileIdentity? = nil,
                             containingAny markers: [Data] = [],
                             chunkSize: Int = LogFiles.chunkSize, _ body: (Data) -> Void) -> LineRead {
        let patterns = LogFiles.patterns(markers)
        guard let reading = files as? any LogFileReading else {
            guard let whole = try? files.contents(atPath: path) else { return LineRead(consumed: 0, reachedEnd: false) }
            let data = offset < UInt64(whole.count) ? whole.subdata(in: Int(offset)..<whole.count) : Data()
            return LineRead(consumed: autoreleasepool { LogFiles.scan(data, patterns, body) }, reachedEnd: true)
        }
        guard let log = try? reading.openLog(atPath: path),
              identity == nil || log.identity == nil || log.identity == identity else {
            return LineRead(consumed: 0, reachedEnd: false)
        }
        var consumed = 0
        var reachedEnd = false
        // The start of a line no chunk so far has ended.
        var carry = Data()
        var position = offset
        // A pool per chunk, around the read too: the chunk itself comes back
        // autoreleased, and without the pool every chunk of the file stays
        // until the whole file is read, as do the parser's objects.
        var more = true
        while more {
            more = autoreleasepool {
                guard let chunk = try? log.read(from: position, upTo: chunkSize) else { return false }
                guard !chunk.isEmpty else {
                    reachedEnd = true
                    return false
                }
                position += UInt64(chunk.count)
                reachedEnd = chunk.count < chunkSize
                var rest = chunk
                if !carry.isEmpty {
                    guard let newline = chunk.firstIndex(of: 0x0A) else {
                        carry.append(chunk)
                        return chunk.count == chunkSize
                    }
                    carry.append(chunk[..<newline])
                    if LogFiles.holds(carry, patterns) { body(carry) }
                    consumed += carry.count + 1
                    carry = Data()
                    rest = chunk[(newline + 1)...]
                }
                let used = LogFiles.scan(rest, patterns, body)
                consumed += used
                if used < rest.count { carry = Data(rest[(rest.startIndex + used)...]) }
                return chunk.count == chunkSize
            }
        }
        return LineRead(consumed: consumed, reachedEnd: reachedEnd)
    }

    /// Every file under `root` whose name `accepts`, in a stable order. A linked
    /// folder is followed once; a link back into the tree is not walked again.
    func walk(_ root: String, accepts: (String) -> Bool) -> [String] {
        var found: [String] = []
        var visited: Set<String> = []
        func visit(_ folder: String) {
            guard visited.insert(files.resolvingSymlinks(inPath: folder)).inserted,
                  let entries = try? files.contentsOfDirectory(atPath: folder) else { return }
            for entry in entries.sorted() {
                let path = folder + "/" + entry
                if files.isDirectory(atPath: path) {
                    visit(path)
                } else if accepts(entry) {
                    found.append(path)
                }
            }
        }
        visit(root)
        return found
    }

    /// The complete lines in `data` that hold any of `markers` (every complete
    /// line when there are none), and how many bytes the complete lines take. A
    /// last line with no newline yet is left for the next read: the CLI may still
    /// be writing it. Lines are found and matched in the raw bytes and only the
    /// lines handed back are copied: most of a transcript is tool output no
    /// counter reads, and the first read goes through gigabytes of it.
    static func completeLines(_ data: Data, containingAny markers: [Data] = []) -> (lines: [Data], consumed: Int) {
        var lines: [Data] = []
        let consumed = scan(data, patterns(markers)) { lines.append($0) }
        return (lines, consumed)
    }

    private static func patterns(_ markers: [Data]) -> [[UInt8]] {
        markers.map { [UInt8]($0) }.filter { !$0.isEmpty }
    }

    private static func holds(_ line: Data, _ patterns: [[UInt8]]) -> Bool {
        line.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            return holds(base, bytes.count, patterns)
        }
    }

    private static func holds(_ line: UnsafeRawPointer, _ length: Int, _ patterns: [[UInt8]]) -> Bool {
        length > 0 && (patterns.isEmpty || patterns.contains { pattern in
            pattern.withUnsafeBytes { memmem(line, length, $0.baseAddress, $0.count) != nil }
        })
    }

    /// Hands `body` each complete line in `data` that holds a pattern, copied,
    /// and returns how many bytes the complete lines take.
    private static func scan(_ data: Data, _ patterns: [[UInt8]], _ body: (Data) -> Void) -> Int {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
            guard let base = bytes.baseAddress else { return 0 }
            var start = 0
            while start < bytes.count, let newline = memchr(base + start, 0x0A, bytes.count - start) {
                let end = base.distance(to: UnsafeRawPointer(newline))
                if holds(base + start, end - start, patterns) {
                    body(Data(bytes: base + start, count: end - start))
                }
                start = end + 1
            }
            return start
        }
    }
}
