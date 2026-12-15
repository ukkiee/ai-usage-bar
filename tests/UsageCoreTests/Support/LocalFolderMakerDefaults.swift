import Foundation
import UsageAdapters
import UsageCore

// The fake makers look folders up on the real disk under their temporary
// folders, as LocalAccountFolderMaker does.
extension AccountFolderMaker {
    public func folderIdentity(atPath path: String) -> FolderIdentity? {
        DarwinFolderInspector().folderIdentity(atPath: path)
    }
}
