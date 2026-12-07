import Foundation
import os
import Testing
@testable import UsageCore

/// An entry of the folders added by hand that does not read as a folder path
/// (a hand edit gone wrong), or the whole list in a shape that does not read,
/// leaves the entries that do read in use. While it is there the run does not
/// know every added folder, so the copy fingerprints are not forgotten, and a
/// save keeps it as it was (G11, AC-2, AC-7, spec 4.14).
@Suite(.timeLimit(.minutes(1))) struct UnreadAddedFolderEntryTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }
    var backup: String { machine.home + "/codex-backup" }
    var other: String { machine.home + "/codex-other" }
    var store: SettingsStore { SettingsStore(environment: machine.environment) }

    init() {
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": "new-access", "refresh_token": "next-refresh"]))
    }

    var refreshTokensSent: [String?] {
        machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.map { request in
            String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&")
                .first { $0.hasPrefix("refresh_token=") }
                .map { String($0.dropFirst("refresh_token=".count)) }
        }
    }

    /// A Codex login five minutes from expiry, the moment the app refreshes it.
    func codexLogin(_ home: String, refreshToken: String) {
        try! FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        machine.writeJSON(Codex.auth(token: Codex.jwt(exp: now + 300, tag: home), refreshToken: refreshToken, accountID: nil), to: home + "/auth.json")
    }

    func refresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    /// "entry": one entry of the list is an object; "field": the list itself is.
    /// Either way the backup's entry is the one that does not read.
    func brokenList(_ kind: String) -> Any {
        kind == "entry" ? [["path": backup], other] as [Any] : ["path": backup]
    }

    /// The settings file as a hand edit left it: nothing but the list.
    func writeSettings(addedFolders: Any) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["addedFolders": addedFolders])
        try data.write(to: URL(fileURLWithPath: store.path))
    }

    /// The backup and the default folder hold one login and are seen as copies.
    func seeTheCopy(using engine: UsageEngine? = nil) async throws {
        codexLogin(machine.path(".codex"), refreshToken: "shared")
        codexLogin(backup, refreshToken: "shared")
        codexLogin(other, refreshToken: "other")
        try store.update { $0.addFolder(backup); $0.addFolder(other) }
        let both = await (engine ?? UsageEngine(environment: machine.environment)).refresh()
        try #require(both.accounts.first { $0.id == backup }?.isCopy == true, "the added folder is seen as a copy")
        try #require(both.accounts.first { $0.id == machine.path(".codex") }?.isCopy == true)
    }

    @Test(arguments: ["entry", "field"])
    func anAddedCopyStaysACopyAfterARoundWithAnAddedFolderThatDidNotRead(_ kind: String) async throws {
        try await seeTheCopy()

        // The real login rotates; a hand edit breaks the backup's entry.
        codexLogin(machine.path(".codex"), refreshToken: "rotated")
        try writeSettings(addedFolders: brokenList(kind))
        let during = await refresh()
        #expect(!during.accounts.contains { $0.id == backup })
        if kind == "entry" {
            #expect(during.accounts.contains { $0.id == other }, "the entry that reads is still an Account")
        }

        // The user puts the list right again.
        try store.save(AppSettings(addedFolders: [backup, other]))
        let again = await refresh()
        let copy = try #require(again.accounts.first { $0.id == backup })
        #expect(copy.isCopy)
        #expect(!refreshTokensSent.contains("shared"))
    }

    /// The round saves the order, the user then changes a setting: the file
    /// still holds what did not read, so the next run does not take the list
    /// for whole.
    @Test(arguments: ["entry", "field"])
    func aSaveKeepsTheAddedFoldersThatDidNotRead(_ kind: String) async throws {
        codexLogin(other, refreshToken: "other")
        try writeSettings(addedFolders: brokenList(kind))
        _ = await refresh()
        try store.update { $0.launchAtLoginSet = true }

        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.path))) as? [String: Any])
        try #require(saved["launchAtLoginSet"] as? Bool == true, "the change was written")
        let list = saved["addedFolders"]
        if kind == "entry" {
            let entries = try #require(list as? [Any])
            #expect(entries.compactMap { $0 as? String } == [other])
            #expect(entries.compactMap { ($0 as? [String: String])?["path"] } == [backup])
        } else {
            #expect((list as? [String: String]) == ["path": backup])
        }
        #expect(store.mayNotKnowAddedFolders)
    }

    var savedFile: [String: Any] {
        get throws {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.path))) as? [String: Any])
        }
    }

    var spentTokenPosts: Int { refreshTokensSent.filter { $0 == "shared" }.count }

    /// A number the app cannot write back as it was (past `Decimal`, or past
    /// `Double` too) beside a path: the path stays in use and on file through a
    /// save, and the list stays not known whole until the user puts it right.
    @Test(arguments: ["1e400", "1e200"], [false, true])
    func aNumberTheAppCannotWriteBackKeepsThePathsBesideIt(_ number: String, first: Bool) async throws {
        let engine = UsageEngine(environment: machine.environment)
        try await seeTheCopy(using: engine)
        codexLogin(machine.path(".codex"), refreshToken: "rotated")
        let path = String(decoding: try JSONEncoder().encode(other), as: UTF8.self)
        let list = first ? "\(number),\(path)" : "\(path),\(number)"
        try Data("{\"addedFolders\":[\(list)]}".utf8).write(to: URL(fileURLWithPath: store.path))
        #expect(store.load().addedFolders == [other])
        #expect(store.mayNotKnowAddedFolders)

        try store.update { $0.launchAtLoginSet = true }
        let saved = try savedFile
        try #require(saved["launchAtLoginSet"] as? Bool == true, "the change was written")
        #expect(saved["addedFolders"] is [Any], "the field is still a list")
        let entries = saved["addedFolders"] as? [Any] ?? []
        #expect(entries.compactMap { $0 as? String } == [other])
        #expect(entries.count == 2, "the number's place is kept")
        #expect(store.load().addedFolders == [other])
        #expect(store.mayNotKnowAddedFolders)

        let during = await engine.refresh()
        #expect(during.accounts.contains { $0.id == other })
        try writeSettings(addedFolders: [backup, other])
        let restored = await engine.refresh()
        #expect(restored.accounts.first { $0.id == backup }?.isCopy == true)
        #expect(spentTokenPosts == 0)
    }

    /// The field is one value instead of a list and the user adds a folder the
    /// way the app does: the new folder reads, the value stays on file without
    /// reading as a path, and the list stays not known whole.
    @Test(arguments: ["string", "object"])
    func aFolderAddedWhereTheListIsOneValueLeavesThatValueUnread(_ kind: String) async throws {
        let engine = UsageEngine(environment: machine.environment)
        try await seeTheCopy(using: engine)
        codexLogin(machine.path(".codex"), refreshToken: "rotated")
        let field: Any = kind == "string" ? "unfinished" : ["path": backup]
        try writeSettings(addedFolders: field)
        #expect(store.mayNotKnowAddedFolders)
        let incomplete = await engine.refresh()

        let picked = machine.home + "/codex-picked"
        codexLogin(picked, refreshToken: "independent")
        let check = await AccountCreation(environment: machine.environment).checkExistingFolder(picked, accounts: incomplete.accounts, settings: store.load())
        try #require(check == .accepted(.codex))
        try store.update { $0.addFolder(picked) }
        #expect(store.load().addedFolders == [picked])
        #expect(store.mayNotKnowAddedFolders)
        let entries = try #require(try savedFile["addedFolders"] as? [Any])
        #expect(entries.compactMap { $0 as? String } == [picked])
        let kept = try JSONSerialization.data(withJSONObject: entries)
        let original = try JSONSerialization.data(withJSONObject: [field], options: .fragmentsAllowed)
        #expect(String(decoding: kept, as: UTF8.self).contains(String(String(decoding: original, as: UTF8.self).dropFirst().dropLast())), "the value is still on file")

        _ = await engine.rediscover(reading: picked)
        try writeSettings(addedFolders: [backup, other])
        let restored = await engine.refresh()
        #expect(restored.accounts.first { $0.id == backup }?.isCopy == true)
        #expect(spentTokenPosts == 0)
    }

    /// The user puts the list right while a round is reading it: the folders the
    /// round looked at and whether it knew them all come from one read, so a
    /// round that did not look at the backup does not forget its copy.
    @Test(arguments: [1, 2])
    func aListPutRightDuringARoundKeepsTheCopy(_ putRightOnRead: Int) async throws {
        let engine = UsageEngine(environment: machine.environment)
        try await seeTheCopy(using: engine)
        codexLogin(machine.path(".codex"), refreshToken: "rotated")
        try writeSettings(addedFolders: brokenList("entry"))
        let whole = try JSONEncoder().encode(AppSettings(addedFolders: [backup, other]))
        let settingsPath = store.path
        // The file is put right just before the first or the second read of it
        // after the round's first write to it.
        let reads = OSAllocatedUnfairLock(initialState: -1)
        machine.files.beforeWrite { path in
            if path == settingsPath { reads.withLock { if $0 == -1 { $0 = 0 } } }
        }
        machine.files.beforeRead { path in
            guard path == settingsPath else { return }
            let now = reads.withLock { count -> Bool in
                guard count >= 0 else { return false }
                count += 1
                return count == putRightOnRead
            }
            if now { try! whole.write(to: URL(fileURLWithPath: path), options: .atomic) }
        }
        _ = await engine.refresh()
        try #require(store.load().addedFolders.contains(backup))
        let again = await engine.refresh()
        #expect(again.accounts.first { $0.id == backup }?.isCopy == true)
        #expect(spentTokenPosts == 0)
    }

    /// The field itself is such a number: a save leaves it unread, never `null`.
    @Test(arguments: ["1e400", "1e200"])
    func aFieldThatIsANumberTheAppCannotWriteBackStaysUnread(_ number: String) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data("{\"addedFolders\":\(number)}".utf8).write(to: URL(fileURLWithPath: store.path))
        #expect(store.mayNotKnowAddedFolders)
        try store.update { $0.launchAtLoginSet = true }
        try #require(try savedFile["launchAtLoginSet"] as? Bool == true, "the change was written")
        #expect(try savedFile["addedFolders"] is [String: Any])
        #expect(store.load().addedFolders.isEmpty)
        #expect(store.mayNotKnowAddedFolders)
    }

    /// A `null` field is no folders, known whole.
    @Test func aNullFieldIsAnEmptyListKnownWhole() throws {
        try writeSettings(addedFolders: NSNull())
        #expect(store.load().addedFolders.isEmpty)
        #expect(!store.mayNotKnowAddedFolders)
    }

    /// Once the list reads whole again without the backup, a round forgets its
    /// copy fingerprint as any removed folder's.
    @Test func theCopyFingerprintIsForgottenOnceTheListReadsWholeWithoutTheFolder() async throws {
        try await seeTheCopy()
        codexLogin(machine.path(".codex"), refreshToken: "rotated")
        try writeSettings(addedFolders: brokenList("entry"))
        _ = await refresh()

        try store.save(AppSettings(addedFolders: [other]))
        #expect(!store.mayNotKnowAddedFolders)
        _ = await refresh()

        try store.update { $0.addFolder(backup) }
        let again = await refresh()
        let added = try #require(again.accounts.first { $0.id == backup })
        #expect(!added.isCopy)
    }
}
