import Foundation
import UsageAdapters
import UsageCore

// The fakes leave locks, owner-only writes, presence and rename to the real
// disk under their temporary folders, so the lock tests see real flock
// behaviour. UsageCore gives no such defaults: it must not reach the disk itself.
extension FileSystem {
    public func lockExisting(atPath path: String, timeout: TimeInterval) throws -> (any HeldLock)? {
        try LocalFileSystem().lockExisting(atPath: path, timeout: timeout)
    }

    public func lockCreating(atPath path: String) throws -> (any HeldLock)? {
        try LocalFileSystem().lockCreating(atPath: path)
    }

    public func lockCreating(atPath path: String, timeout: TimeInterval) throws -> any HeldLock {
        try LocalFileSystem().lockCreating(atPath: path, timeout: timeout)
    }

    public func writeOwnerOnly(_ data: Data, toPath path: String) throws {
        try LocalFileSystem().writeOwnerOnly(data, toPath: path)
    }

    public func presence(atPath path: String) -> PathPresence {
        LocalFileSystem().presence(atPath: path)
    }

    public func rename(atPath path: String, toPath destination: String) throws {
        try LocalFileSystem().rename(atPath: path, toPath: destination)
    }

    public func removeFile(atPath path: String) throws {
        try LocalFileSystem().removeFile(atPath: path)
    }
}
