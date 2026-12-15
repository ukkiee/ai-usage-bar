import Darwin
import Foundation
import UsageCore

public struct DarwinFolderInspector: FolderInspector {
    public init() {}

    public func folderIdentity(atPath path: String) -> FolderIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FolderIdentity(info)
    }

    public func look(following path: String) -> FollowedPath {
        var info = stat()
        if stat(path, &info) == 0 { return .found(FolderIdentity(info), isFolder: info.st_mode & S_IFMT == S_IFDIR) }
        return errno == ENOENT || errno == ENOTDIR ? .missing : .unknown
    }

    public func entryExists(atPath path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    public func physicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public func links(in folder: String) -> [String]? {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        var links: [String] = []
        for entry in entries {
            let path = folder + "/" + entry
            var info = stat()
            guard lstat(path, &info) == 0 else {
                // Gone since the listing: no name of it is left.
                if errno == ENOENT { continue }
                return nil
            }
            if info.st_mode & S_IFMT == S_IFLNK { links.append(path) }
        }
        return links
    }

    public func openFolder(atPath path: String) -> (any HeldFolderAtPath)? {
        let parent = Darwin.open((path as NSString).deletingLastPathComponent, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { return nil }
        let name = (path as NSString).lastPathComponent
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            Darwin.close(parent)
            return nil
        }
        return FolderAtPath(name: name, parent: parent, descriptor: descriptor)
    }
}

extension FolderIdentity {
    init(_ info: stat) {
        self.init(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }
}

/// A folder held by its open descriptor, its identity taken from it.
class OpenFolder: HeldFolder, @unchecked Sendable {
    let descriptor: Int32
    let identity: FolderIdentity?

    init(descriptor: Int32) {
        self.descriptor = descriptor
        var info = stat()
        identity = fstat(descriptor, &info) == 0 ? FolderIdentity(info) : nil
    }

    deinit { Darwin.close(descriptor) }

    /// Read through a fresh open of the folder, whose own position is left alone.
    func names() -> [String]? {
        let listing = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard listing >= 0 else { return nil }
        guard let directory = fdopendir(listing) else {
            Darwin.close(listing)
            return nil
        }
        defer { closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return errno == 0 ? names : nil
    }

    func entry(named name: String) -> FolderEntry {
        var info = stat()
        if fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            return .found(FolderIdentity(info), isFolder: info.st_mode & S_IFMT == S_IFDIR)
        }
        return errno == ENOENT ? .missing : .unknown
    }

    func openFolder(named name: String) -> (any HeldFolder)? {
        let inner = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return inner >= 0 ? OpenFolder(descriptor: inner) : nil
    }
}

/// An open folder held with the folder it was opened in, so its name there
/// can be looked up again without following a link.
final class FolderAtPath: OpenFolder, HeldFolderAtPath, @unchecked Sendable {
    private let parent: Int32
    private let name: String

    init(name: String, parent: Int32, descriptor: Int32) {
        self.name = name
        self.parent = parent
        super.init(descriptor: descriptor)
    }

    deinit { Darwin.close(parent) }

    func isAtItsPath() -> Bool {
        guard let identity else { return false }
        var info = stat()
        return fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFDIR && FolderIdentity(info) == identity
    }

    var currentPath: String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let result = buffer.withUnsafeMutableBytes { fcntl(descriptor, F_GETPATH, $0.baseAddress!) }
        return result == 0 ? String(cString: buffer) : nil
    }
}
