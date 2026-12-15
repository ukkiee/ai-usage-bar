import Foundation

/// The looks at folders the new-account flow takes by device and inode, and
/// through folders held open, so a folder or link put in place of the one it
/// made is never taken for it (spec 4.10, 4.14). `FileSystem` answers by
/// path only.
public protocol FolderInspector: Sendable {
    /// The folder at `path` itself, never followed through a link; nil for a
    /// link, anything not a folder, or nothing there.
    func folderIdentity(atPath path: String) -> FolderIdentity?
    /// What `path` leads to, a link at the name followed.
    func look(following path: String) -> FollowedPath
    /// Anything at `path` itself, a link to nowhere included.
    func entryExists(atPath path: String) -> Bool
    /// `path` as `realpath(3)` spells it; nil when it cannot be resolved.
    func physicalPath(_ path: String) -> String?
    /// The paths of the symbolic links directly in `folder`; nil when it
    /// cannot be listed or an entry still there cannot be looked at.
    func links(in folder: String) -> [String]?
    /// The folder at `path`, opened without following a link at its name,
    /// together with the folder it is in; nil when either cannot be opened.
    func openFolder(atPath path: String) -> (any HeldFolderAtPath)?
}

extension FolderInspector {
    /// The folder `path` leads to, through a link at the name too; nil for
    /// anything not a folder, or nothing there.
    public func folderIdentity(following path: String) -> FolderIdentity? {
        guard case .found(let identity, isFolder: true) = look(following: path) else { return nil }
        return identity
    }
}

public enum FollowedPath: Equatable, Sendable {
    case found(FolderIdentity, isFolder: Bool)
    /// Nothing there by that name (ENOENT, ENOTDIR), a link to nowhere included.
    case missing
    /// The name could not be looked up.
    case unknown
}

public enum FolderEntry: Equatable, Sendable {
    case found(FolderIdentity, isFolder: Bool)
    /// Nothing by that name (ENOENT).
    case missing
    case unknown
}

/// A folder held open: what it holds is looked at in it, even after another
/// folder took its path. Let go, it is closed.
public protocol HeldFolder: AnyObject, Sendable {
    /// nil when the file system could not say.
    var identity: FolderIdentity? { get }
    /// The names in it, "." and ".." left out; nil when it cannot be listed.
    func names() -> [String]?
    /// What is at `name` in it, a link not followed.
    func entry(named name: String) -> FolderEntry
    /// The folder at `name` in it, opened without following a link; nil
    /// when it cannot be opened.
    func openFolder(named name: String) -> (any HeldFolder)?
}

/// A held folder that also holds the folder it was opened in.
public protocol HeldFolderAtPath: HeldFolder {
    /// Its path still names this very folder, not one made again or a link.
    func isAtItsPath() -> Bool
    /// Where it is now, as the file system names it.
    var currentPath: String? { get }
}
