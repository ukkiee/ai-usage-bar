import Foundation
import UsageCore

extension LocalFileSystem: LogFileReading {
    package func fileInfo(atPath path: String) -> LogFileInfo? {
        var status = stat()
        guard stat(path, &status) == 0 else { return nil }
        let modified = status.st_mtimespec
        return LogFileInfo(
            size: UInt64(max(0, status.st_size)),
            modified: Date(timeIntervalSince1970: Double(modified.tv_sec) + Double(modified.tv_nsec) / 1_000_000_000),
            identity: LogFileIdentity(status)
        )
    }

    package func openLog(atPath path: String) throws -> any OpenLogFile {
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
