import Foundation

/// What one look at a log file tells: one `stat`, since a refresh looks at
/// every log file and most have not changed.
package struct LogFileInfo: Equatable, Sendable {
    package var size: UInt64
    /// nil when the file system cannot say.
    package var modified: Date?
    /// The same through a rename and at every hard link, so a log moved to
    /// another folder (Codex archiving a rollout) or linked there is known as
    /// the file already read. nil when the file system cannot say.
    package var identity: LogFileIdentity?

    package init(size: UInt64, modified: Date?, identity: LogFileIdentity?) {
        self.size = size
        self.modified = modified
        self.identity = identity
    }
}

/// A file's device and inode numbers.
package struct LogFileIdentity: Hashable, Sendable {
    package var device: UInt64
    package var inode: UInt64

    package init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// What the ledger needs from the file system beyond `FileSystem`: sizes, dates,
/// identities and reads from an offset, so a refresh reads only what was appended.
package protocol LogFileReading: Sendable {
    /// nil when there is no file at `path`.
    func fileInfo(atPath path: String) -> LogFileInfo?
    /// The file at `path`, opened once. Its reads stay with that file even when
    /// it is renamed or another file takes the path while it is read.
    func openLog(atPath path: String) throws -> any OpenLogFile
}

/// One log file, opened.
package protocol OpenLogFile: AnyObject {
    /// The opened file's own identity, which is not the one a look at its path
    /// found earlier when another file has taken the path since. nil when the
    /// file system cannot say.
    var identity: LogFileIdentity? { get }
    /// At most `count` bytes from `offset`; fewer only at the end of the file.
    func read(from offset: UInt64, upTo count: Int) throws -> Data
}
