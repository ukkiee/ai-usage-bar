import Foundation
import Testing
@testable import UsageCore

/// A run that could not read the settings file does not know the folders added
/// by hand, so it counts as a round with a login it could not read: the copy
/// fingerprints are not forgotten (G11, AC-2, spec 4.14). Whether the file was
/// set aside or left in place with the settings in memory.
@Suite(.timeLimit(.minutes(1))) struct UnknownAddedFolderTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }
    var backup: String { machine.home + "/codex-backup" }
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

    @Test(arguments: [false, true])
    func anAddedCopyStaysACopyAfterARunThatCouldNotReadTheSettings(renameRefused: Bool) async throws {
        codexLogin(machine.path(".codex"), refreshToken: "shared")
        codexLogin(backup, refreshToken: "shared")
        try store.update { $0.addFolder(backup) }
        let both = await refresh()
        try #require(both.accounts.map(\.isCopy) == [true, true], "the added folder is seen as a copy")

        // The real login rotates; the settings file breaks before the next round.
        codexLogin(machine.path(".codex"), refreshToken: "rotated")
        try Data("{ not json".utf8).write(to: URL(fileURLWithPath: store.path))
        if renameRefused { machine.files.refuseRenames() }
        _ = await refresh()

        // The user adds the folder again in the same run.
        try store.update { $0.addFolder(backup) }
        let again = await refresh()
        let copy = try #require(again.accounts.first { $0.id == backup })
        #expect(copy.isCopy)
        #expect(!refreshTokensSent.contains("shared"))
    }

    /// A run started after an earlier one set the settings aside: it reads the
    /// defaults as they are, yet while `settings.json.bad` is there the folders
    /// added by hand are still unknown (spec 4.14). A link left there counts too.
    @Test(arguments: [false, true])
    func anAddedCopyStaysACopyWhileTheSetAsideSettingsAreThere(asLink: Bool) async throws {
        codexLogin(machine.path(".codex"), refreshToken: "shared")
        codexLogin(backup, refreshToken: "shared")
        try store.update { $0.addFolder(backup) }
        let both = await refresh()
        try #require(both.accounts.map(\.isCopy) == [true, true], "the added folder is seen as a copy")

        // An earlier run set the settings aside; this run starts on the defaults.
        if asLink {
            try FileManager.default.removeItem(atPath: store.path)
            try FileManager.default.createSymbolicLink(atPath: store.setAsidePath, withDestinationPath: machine.root + "/gone")
        } else {
            try FileManager.default.moveItem(atPath: store.path, toPath: store.setAsidePath)
        }
        try store.save(AppSettings())
        codexLogin(machine.path(".codex"), refreshToken: "rotated")
        _ = await refresh()

        try store.update { $0.addFolder(backup) }
        let again = await refresh()
        let copy = try #require(again.accounts.first { $0.id == backup })
        #expect(copy.isCopy)
        #expect(!refreshTokensSent.contains("shared"))
    }

    /// Once the set-aside file is gone, a round without the added folder
    /// forgets its copy fingerprint as any removed folder's.
    @Test func theCopyFingerprintIsForgottenOnceTheSetAsideSettingsAreGone() async throws {
        codexLogin(machine.path(".codex"), refreshToken: "shared")
        codexLogin(backup, refreshToken: "shared")
        try store.update { $0.addFolder(backup) }
        _ = await refresh()

        try FileManager.default.moveItem(atPath: store.path, toPath: store.setAsidePath)
        try store.save(AppSettings())
        codexLogin(machine.path(".codex"), refreshToken: "rotated")
        _ = await refresh()
        try FileManager.default.removeItem(atPath: store.setAsidePath)
        _ = await refresh()

        try store.update { $0.addFolder(backup) }
        let again = await refresh()
        let added = try #require(again.accounts.first { $0.id == backup })
        #expect(!added.isCopy)
    }
}
