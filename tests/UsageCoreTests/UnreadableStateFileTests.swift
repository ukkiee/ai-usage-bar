import Foundation
import Testing
@testable import UsageCore

/// A state file that holds a broken entry or cannot be read costs only what it
/// must (spec 4.14, G6, G17): a stored Reading that is not an object drops that
/// Account alone, an older multi-line file keeps its sound Accounts, and a
/// `readings.json` the app cannot read is never written over, but joined with
/// the new Readings once it reads again.
@Suite(.timeLimit(.minutes(1))) struct StoredReadingDamageTests {
    let machine = FakeMachine()
    var claude: String { machine.path(".claude") }
    var codex: String { machine.path(".codex") }
    var path: String { machine.state + "/readings.json" }

    init() {
        machine.makeClaudeAccount(".claude")
        machine.makeCodexAccount(".codex")
    }

    func line(_ id: String, _ provider: String, used: String) -> String {
        StoredReadingLineTests.line(id, provider: provider, used: used)
    }

    func write(_ text: String) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    func setMode(_ mode: Int, _ path: String) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    func used(_ snapshot: Snapshot, _ id: String) -> Double? {
        snapshot.accounts.first { $0.id == id }?.reading?.window("weekly")?.used
    }

    @Test(arguments: ["null", "27", "\"27\"", "true"], [false, true])
    func aStoredReadingThatIsNotAnObjectDropsOnlyThatAccount(value: String, enveloped: Bool) async throws {
        let entries = line(claude, "claude", used: "77") + ",\n\"" + codex + "\":" + value
        try write(enveloped ? "{\"version\":1,\"accounts\":{\n" + entries + "\n}}\n" : "{\n" + entries + "\n}\n")

        let restored = await machine.restore()

        #expect(used(restored, claude) == 77)
        #expect(restored.accounts.first { $0.id == codex }?.reading == nil)
    }

    /// The shape builds before the one-line format wrote: the whole file pretty
    /// printed, each Account's Reading over many lines.
    @Test func aSyntaxErrorInAMultiLineFileLosesOnlyThatAccount() async throws {
        struct PreviousFile: Encodable { var version = 1; var accounts: [String: UsageReading] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let accounts = try decoder.decode([String: UsageReading].self, from: Data(("{" + line(claude, "claude", used: "77") + "," + line(codex, "codex", used: "27") + "}").utf8))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let previous = String(decoding: try encoder.encode(PreviousFile(accounts: accounts)), as: UTF8.self)
        try write(previous)
        let sound = await machine.restore()
        #expect(used(sound, claude) == 77 && used(sound, codex) == 27)

        let damaged = previous.replacingOccurrences(of: "\"used\" : 27", with: "\"used\" : 2 7")
        try #require(damaged != previous)
        try write(damaged)
        let restored = await machine.restore()

        #expect(used(restored, claude) == 77)
        #expect(restored.accounts.first { $0.id == codex }?.reading == nil)
    }

    @Test func readingsThatCannotBeReadAreNotWrittenOverAndAreJoinedOnceTheyRead() async throws {
        let original = "{\n" + line(claude, "claude", used: "77") + ",\n" + line(codex, "codex", used: "13") + "\n}\n"
        try write(original)
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        setMode(0o000, path)
        defer { setMode(0o600, path) }
        let engine = UsageEngine(environment: machine.environment)

        let first = await engine.refresh()
        #expect(first.accounts.first { $0.id == codex }?.reading != nil)
        setMode(0o600, path)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == original)

        machine.clock.advance(by: 60)
        let second = await engine.refresh()
        let codexNow = try #require(second.accounts.first { $0.id == codex }?.reading)
        let restored = await machine.restore()

        #expect(used(restored, claude) == 77)
        #expect(restored.accounts.first { $0.id == codex }?.reading?.capturedAt == codexNow.capturedAt)
    }
}

/// "There is no file" only when the file system says so (ENOENT, ENOTDIR). A
/// path behind a folder that may not be searched, or a link whose target may
/// not be reached, is a file there but unread: a copy's fingerprint is kept
/// (G11) and a settings file or its link is neither written over nor lost (G12).
@Suite(.serialized, .timeLimit(.minutes(1))) struct UnknownPresenceTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }
    var settingsFile: String { machine.state + "/settings.json" }
    var badFile: String { machine.state + "/settings.json.bad" }

    init() {
        machine.http.reply(to: Claude.usageURL, body: Fixture.capturedBody("claude-usage-1.json"))
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": "new-access", "refresh_token": "next-refresh"]))
    }

    func setMode(_ mode: Int, _ path: String) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    func codexLogin(_ folder: String, refreshToken: String) {
        machine.makeCodexAccount(folder, token: Codex.jwt(exp: now + 300, tag: folder), refreshToken: refreshToken)
    }

    @discardableResult
    func restartAndRefresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    var refreshTokensSent: [String?] {
        machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.map { request in
            String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&")
                .first { $0.hasPrefix("refresh_token=") }
                .map { String($0.dropFirst("refresh_token=".count)) }
        }
    }

    func writeSettings(_ text: String) throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: settingsFile))
    }

    @Test func aBackupFolderThatCannotBeSearchedForARoundIsStillACopyAfter() async throws {
        codexLogin(".codex", refreshToken: "shared")
        codexLogin(".codex-backup", refreshToken: "shared")
        await restartAndRefresh()
        codexLogin(".codex", refreshToken: "rotated")
        let backup = machine.path(".codex-backup")
        setMode(0o000, backup)
        defer { setMode(0o755, backup) }

        await restartAndRefresh()
        setMode(0o755, backup)
        let after = await restartAndRefresh()

        #expect(after.accounts.first { $0.home == backup }?.isCopy == true)
        #expect(!refreshTokensSent.contains("shared"))
    }

    @Test func aHomeFolderThatCannotBeListedForARoundForgetsNoCopy() async throws {
        codexLogin(".codex", refreshToken: "shared")
        codexLogin(".codex-backup", refreshToken: "shared")
        await restartAndRefresh()
        codexLogin(".codex", refreshToken: "rotated")
        setMode(0o000, machine.home)
        defer { setMode(0o755, machine.home) }

        await restartAndRefresh()
        setMode(0o755, machine.home)
        let after = await restartAndRefresh()

        #expect(after.accounts.first { $0.home == machine.path(".codex-backup") }?.isCopy == true)
        #expect(!refreshTokensSent.contains("shared"))
    }

    @Test func aCopyRecordInAStateFolderThatCannotBeSearchedAllowsNoRefresh() throws {
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data(("{\n\"" + LoginCopies.fingerprint("shared") + "\":{\"at\":\"2026-12-01T09:00:00Z\"}\n}\n").utf8)
            .write(to: URL(fileURLWithPath: machine.state + "/login-copies.json"))
        setMode(0o600, machine.state)
        defer { setMode(0o755, machine.state) }

        let copies = LoginCopies(environment: machine.environment)

        #expect(!copies.allowsRefreshing("shared"))
        #expect(!copies.allowsRefreshing("another"))
    }

    @Test func aSettingsLinkWhoseTargetCannotBeReachedIsSetAsideItself() async throws {
        let outside = machine.root + "/outside"
        let target = outside + "/settings.json"
        let original = "{ \"order\": [\"keep-me\"] }"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try Data(original.utf8).write(to: URL(fileURLWithPath: target))
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: settingsFile, withDestinationPath: target)
        setMode(0o000, outside)
        defer { setMode(0o755, outside) }
        machine.makeClaudeAccount(".claude")

        await restartAndRefresh()
        _ = try SettingsStore(environment: machine.environment).update { $0.setName("일", for: machine.path(".claude")) }
        setMode(0o755, outside)

        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: badFile)) == target)
        #expect(FileManager.default.contents(atPath: target) == Data(original.utf8))
    }

    @Test func anUnreadableSettingsFileIsSetAsideThroughTheGivenFileSystem() throws {
        try writeSettings("{ \"order\": [ oops")

        _ = SettingsStore(environment: machine.environment).load()

        #expect(machine.files.renames == [[settingsFile, badFile]])
        #expect(FileManager.default.fileExists(atPath: badFile))
    }

    @Test func aSetAsideTheFileSystemRefusesLeavesTheFileAndKeepsChangesInMemory() throws {
        let original = "{ \"order\": [ oops"
        try writeSettings(original)
        machine.files.refuseRenames()
        let store = SettingsStore(environment: machine.environment)

        _ = store.load()
        try store.update { $0.order = ["kept"] }

        #expect(machine.files.renames == [[settingsFile, badFile]])
        #expect(FileManager.default.contents(atPath: settingsFile) == Data(original.utf8))
        #expect(!FileManager.default.fileExists(atPath: badFile))
        #expect(SettingsStore(environment: machine.environment).load().order == ["kept"])
    }
}

/// A refresh token is never sent while it may be spent (G11, AC-2, AC-7): one
/// the lost-rotation record holds, one the record cannot be read to rule out,
/// or one this run saw held twice and could not write down.
@Suite(.timeLimit(.minutes(1))) struct SpentTokenTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }
    var lostPath: String { machine.state + "/rotation-lost.json" }

    init() {
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(["access_token": "new-access", "refresh_token": "next-refresh"]))
    }

    func setMode(_ mode: Int, _ path: String) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    func codexLogin(_ folder: String, refreshToken: String) {
        machine.makeCodexAccount(folder, token: Codex.jwt(exp: now + 300, tag: folder), refreshToken: refreshToken)
    }

    @discardableResult
    func restartAndRefresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    var refreshTokensSent: [String?] {
        machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.map { request in
            String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&")
                .first { $0.hasPrefix("refresh_token=") }
                .map { String($0.dropFirst("refresh_token=".count)) }
        }
    }

    func spentRecord(home: String, token: String) -> Data {
        Data(("{\n\"" + home + "\":{\"at\":\"2026-12-01T09:00:00Z\",\"consumedRefreshSha256\":\"" + LoginCopies.fingerprint(token) + "\"}\n}\n").utf8)
    }

    @Test func aLostRotationRecordThatReadsAgainBeforeTheClaimSendsNothing() async throws {
        codexLogin(".codex", refreshToken: "spent")
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try spentRecord(home: machine.path(".codex"), token: "spent").write(to: URL(fileURLWithPath: lostPath))
        setMode(0o000, lostPath)
        defer { setMode(0o600, lostPath) }
        let reads = Box<Int>()
        let lostPath = lostPath
        machine.files.beforeRead { path in
            guard path == lostPath else { return }
            let count = (reads.value ?? 0) + 1
            reads.set(count)
            if count > 1 { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        }

        await restartAndRefresh()

        #expect(refreshTokensSent.isEmpty)
    }

    @Test(arguments: [true, false])
    func aTokenRecordedAsSpentJustBeforeTheClaimIsNotSent(sameHome: Bool) async throws {
        codexLogin(".codex", refreshToken: "spent")
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: lostPath))
        let record = spentRecord(home: sameHome ? machine.path(".codex") : machine.path(".codex-elsewhere"), token: "spent")
        let reads = Box<Int>()
        let lostPath = lostPath
        machine.files.beforeRead { path in
            guard path == lostPath else { return }
            let count = (reads.value ?? 0) + 1
            reads.set(count)
            if count == 2 { try? record.write(to: URL(fileURLWithPath: path)) }
        }

        await restartAndRefresh()

        #expect((reads.value ?? 0) >= 2)
        #expect(refreshTokensSent.isEmpty)
    }

    @Test func aCopySeenWhileItsRecordCouldNotBeWrittenStaysACopyThroughTheRun() async throws {
        codexLogin(".codex", refreshToken: "shared")
        codexLogin(".codex-backup", refreshToken: "shared")
        try FileManager.default.createDirectory(atPath: machine.state + "/claude-probe", withIntermediateDirectories: true)
        setMode(0o555, machine.state)
        defer { setMode(0o755, machine.state) }

        let both = await restartAndRefresh()
        #expect(both.accounts.filter(\.isCopy).count == 2)
        setMode(0o755, machine.state)
        codexLogin(".codex", refreshToken: "rotated")
        let after = await restartAndRefresh()

        #expect(after.accounts.first { $0.home == machine.path(".codex-backup") }?.isCopy == true)
        #expect(!refreshTokensSent.contains("shared"))
        let record = String(decoding: FileManager.default.contents(atPath: machine.state + "/login-copies.json") ?? Data(), as: UTF8.self)
        #expect(record.contains(LoginCopies.fingerprint("shared")))
    }
    /// The round that cannot read the record sends nothing, even when the record
    /// reads again (holding nothing for this login) by the time the token would go.
    @Test func aRoundThatCannotReadTheLostRotationRecordSendsNoToken() async throws {
        codexLogin(".codex", refreshToken: "live")
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: lostPath))
        setMode(0o000, lostPath)
        defer { setMode(0o600, lostPath) }
        let reads = Box<Int>()
        let lostPath = lostPath
        machine.files.beforeRead { path in
            guard path == lostPath else { return }
            let count = (reads.value ?? 0) + 1
            reads.set(count)
            if count > 1 { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        }

        let first = await restartAndRefresh()

        #expect(first.accounts.count == 1)
        #expect(refreshTokensSent.isEmpty)
        #expect(!machine.files.writes.contains(lostPath))
    }
}
