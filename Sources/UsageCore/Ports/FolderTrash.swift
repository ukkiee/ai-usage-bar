import Foundation

/// Moves a folder to the Trash, where the user can put it back. The app passes
/// `FileManager.trashItem`; tests pass a stand-in.
public protocol FolderTrash: Sendable {
    func trashItem(atPath path: String) throws
}
