import Foundation
import UsageCore

public struct LocalAccountFolderMaker: AccountFolderMaker {
    /// Nil: a folder to move to the Trash stays where it is.
    private let trash: (any FolderTrash)?

    public init(trash: (any FolderTrash)? = nil) {
        self.trash = trash
    }

    public func trashFolder(atPath path: String) throws {
        guard let trash else { throw NoTrash() }
        try trash.trashItem(atPath: path)
    }

    public func createDirectory(atPath path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    }

    public func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    public func folderIdentity(atPath path: String) -> FolderIdentity? {
        DarwinFolderInspector().folderIdentity(atPath: path)
    }
}
