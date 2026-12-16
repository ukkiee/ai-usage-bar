import Foundation
import Testing
import UsageAdapters
import UsageCore

/// The real update folders: what makeUniqueFolder hands back is a folder
/// that exists, is the owner's alone, and is new on every call.
@Suite struct LocalUpdateFilesTests {
    private let files = LocalUpdateFiles()

    @Test func aUniqueFolderIsMadeWhereItsPathSays() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("LocalUpdateFilesTests-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: parent) }

        let first = try files.makeUniqueFolder(in: parent, prefix: "ai-usage-bar-update.")
        let second = try files.makeUniqueFolder(in: parent, prefix: "ai-usage-bar-update.")
        #expect(first != second)
        for made in [first, second] {
            #expect((made as NSString).deletingLastPathComponent == parent)
            let name = (made as NSString).lastPathComponent
            #expect(name.hasPrefix("ai-usage-bar-update."))
            #expect(name.count == "ai-usage-bar-update.".count + 6)
            let attributes = try FileManager.default.attributesOfItem(atPath: made)
            #expect(attributes[.type] as? FileAttributeType == .typeDirectory)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: parent)) == Set([first, second].map { ($0 as NSString).lastPathComponent }))
    }

    @Test func aMissingParentIsNamedInTheFailure() {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("LocalUpdateFilesTests-missing-\(UUID().uuidString)").path
        #expect(throws: UpdateFilesFailure(path: parent, reason: String(cString: strerror(ENOENT)))) {
            try files.makeUniqueFolder(in: parent, prefix: "x.")
        }
    }
}
