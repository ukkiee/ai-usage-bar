import Foundation

/// Makes a new Account's folder and its shared links, and moves a folder the
/// flow made, whole, to the Trash once the flow ended without a login
/// (`NewAccountFolder`). It overwrites and deletes nothing, and this is the
/// only way the new-account flow writes under the user's home (spec 4.10).
public protocol AccountFolderMaker: Sendable {
    func createDirectory(atPath path: String) throws
    func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws
    /// The plan uses the folder at `path` as it is: its links go into it.
    func useExistingFolder(atPath path: String) throws
    /// The folder at `path` itself, never followed through a link; nil for a
    /// link, anything not a folder, or nothing there.
    func folderIdentity(atPath path: String) -> FolderIdentity?
    /// Moves the folder at `path`, whole, to the Trash, where the user can put
    /// it back. A maker with no Trash throws, and the folder stays.
    func trashFolder(atPath path: String) throws
}

/// A folder as the file system knows it: the same path made again, or a link
/// put in its place, is another.
public struct FolderIdentity: Hashable, Sendable {
    let device: Int64
    let inode: UInt64

    package init(device: Int64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    enum Match {
        case same
        case other
        /// The name could not be looked up: it may be this folder.
        case unknown
    }

    /// Whether `path`, followed, is this folder. Nothing there by that name,
    /// or a link to nowhere, is another: this folder is still at its own path.
    func match(_ path: String, in folders: any FolderInspector) -> Match {
        switch folders.look(following: path) {
        case .found(let identity, _): return identity == self ? .same : .other
        case .missing: return .other
        case .unknown: return .unknown
        }
    }
}

/// The folder just made, or the one at a path used as it was, could not be
/// told by its identity: nothing more is made in it, and it is not the flow's.
public struct UnconfirmedFolder: Error, Equatable {}

/// A maker with no Trash: a folder it is asked to move stays.
package struct NoTrash: Error {
    package init() {}
}

extension AccountFolderMaker {
    public func useExistingFolder(atPath path: String) throws {}

    public func trashFolder(atPath path: String) throws {
        throw NoTrash()
    }
}
