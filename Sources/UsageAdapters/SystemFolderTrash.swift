import Foundation
import UsageCore

/// The user's own Trash.
public struct SystemFolderTrash: FolderTrash {
    public init() {}

    public func trashItem(atPath path: String) throws {
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
    }
}
