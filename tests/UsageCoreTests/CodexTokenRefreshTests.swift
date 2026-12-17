import Foundation
import Testing
@testable import UsageCore

/// Codex token refresh: when it is asked for, what is sent, and
/// how the rotated login is saved into the one credential file the app writes.
@Suite struct CodexTokenRefreshTests {
    static let tokenURL = "https://auth.openai.com/oauth/token"

    let machine = FakeMachine()
    var now: Double { machine.clock.now().timeIntervalSince1970 }

    init() {
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
    }

    /// A Codex home whose access token expires `secondsLeft` after the fake now.
    func makeAccount(_ folder: String = ".codex", secondsLeft: Double, refreshToken: String = "old-refresh") -> String {
        let access = Codex.jwt(exp: now + secondsLeft, tag: "old")
        machine.makeCodexAccount(folder, token: access, refreshToken: refreshToken, accountID: "acct-1")
        return access
    }

    func refresh() async -> Snapshot {
        await UsageEngine(environment: machine.environment).refresh()
    }

    var tokenRequests: [HTTPRequest] { machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL } }
    var usageBearers: [String?] {
        machine.http.requests.filter { $0.url.absoluteString == Codex.usageURL }.map { $0.headers["Authorization"] }
    }

    func form(_ request: HTTPRequest) -> [String: String] {
        let pairs = String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&").map { pair -> (String, String) in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            return (parts[0], (parts.count > 1 ? parts[1] : "").removingPercentEncoding ?? "")
        }
        return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }

    // MARK: When

    @Test func aTokenWithThreeHundredSecondsLeftIsRefreshed() async {
        _ = makeAccount(secondsLeft: 300)

        _ = await refresh()

        #expect(tokenRequests.count == 1)
    }

    @Test func aTokenWithSixHundredAndOneSecondsLeftIsNotRefreshed() async {
        let access = makeAccount(secondsLeft: 601)

        _ = await refresh()

        #expect(tokenRequests.isEmpty)
        #expect(usageBearers == ["Bearer \(access)"])
    }

    /// Login Sync keeps the key of the new token before `auth.json` holds it,
    /// so a crash between the two never leaves a token on disk with no key.
    @Test func theNewTokenIsHandedOnBeforeAuthJsonHoldsIt() async throws {
        let access = makeAccount(secondsLeft: 300)
        answerRefresh(Self.rotated)
        let path = machine.path(".codex") + "/auth.json"
        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var calls: [(token: String, onDisk: String?)] = []
        }
        let seen = Seen()
        var refresh = CodexTokenRefresh(environment: machine.environment)
        refresh.beforeSave = { token in
            let stored = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))) as? [String: Any]
            let onDisk = (stored?["tokens"] as? [String: Any])?["refresh_token"] as? String
            seen.lock.withLock { seen.calls.append((token, onDisk)) }
            return true
        }
        let account = AccountSnapshot(provider: .codex, home: machine.path(".codex"), name: "codex", isDefault: true)

        let resolved = await refresh.resolve(account, auth: CodexAuth(accessToken: access, refreshToken: "old-refresh", accountID: "acct-1"), mayAsk: { true })

        #expect(resolved.refreshToken == "new-refresh")
        #expect(seen.calls.map(\.token) == ["new-refresh"])
        #expect(seen.calls.map(\.onDisk) == ["old-refresh"])
    }

    /// Codex renews at five minutes left; the app one five-minute round before
    /// it, so a running app renews first and Codex finds the new login.
    @Test func aTokenIsRefreshedARoundBeforeCodexWould() async {
        _ = makeAccount(secondsLeft: 600)

        _ = await refresh()

        #expect(tokenRequests.count == 1)
    }

    @Test func theRefreshRequestIsTheFormSpecFourThreeNames() async throws {
        _ = makeAccount(secondsLeft: 300, refreshToken: "old/refresh+=")

        _ = await refresh()

        let request = try #require(tokenRequests.first)
        #expect(request.method == "POST")
        #expect(request.headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(form(request) == [
            "grant_type": "refresh_token",
            "client_id": "app_EMoamEEZ73f0CkXaXp7hrann",
            "refresh_token": "old/refresh+=",
        ])
        #expect(request.timeout == 15)
    }

    // MARK: Saving the rotated login

    static let oldRefreshSHA = "93dd6d39cf0a73f62182459fbcbbd0dfaa9974b15193ad5b609fe181f7b0c6fa"
    static let newRefreshSHA = "149d5e49de35bb02c7539da4776649f8fc61ca6a62270ef3f415d93ba216ef43"

    var authPath: String { machine.path(".codex/auth.json") }
    var lostPath: String { machine.state + "/rotation-lost.json" }

    func storedAuth() -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: authPath))) as! [String: Any]
    }

    func storedTokens() -> [String: Any] { storedAuth()["tokens"] as! [String: Any] }

    func answerRefresh(_ object: Any, status: Int = 200) {
        machine.http.reply(to: Self.tokenURL, status: status, body: Fixture.body(object))
    }

    static let rotated = ["access_token": "new-access", "refresh_token": "new-refresh", "id_token": "new-id"]

    @Test func theRotatedLoginIsSavedAndEveryOtherFieldStays() async throws {
        _ = makeAccount(secondsLeft: 60)
        let before = storedAuth()
        answerRefresh(Self.rotated)

        _ = await refresh()

        let after = storedAuth()
        let tokens = after["tokens"] as! [String: Any]
        #expect(tokens["access_token"] as? String == "new-access")
        #expect(tokens["refresh_token"] as? String == "new-refresh")
        #expect(tokens["id_token"] as? String == "new-id")
        #expect(tokens["account_id"] as? String == "acct-1")
        #expect(tokens["login_owner_id"] as? String == "<str 43>")
        #expect(tokens["oauth_provenance"] as? [String: String] == ["issuer": "<str 23>", "client_id": "<str 28>"])
        #expect(after["auth_mode"] as? String == "chatgpt")
        #expect(after["OPENAI_API_KEY"] is NSNull)
        #expect(after["last_refresh"] as? String == "2026-12-01T09:14:03.000Z")
        #expect(Set(after.keys) == Set(before.keys))
        #expect(Set(tokens.keys) == Set((before["tokens"] as! [String: Any]).keys))
        #expect(usageBearers == ["Bearer new-access"])
        #expect(machine.writesUnderHome == [authPath])
    }

    @Test func theSavedFileKeepsItsOwnerOnlyMode() async throws {
        _ = makeAccount(secondsLeft: 60)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authPath)
        answerRefresh(Self.rotated)

        _ = await refresh()

        let mode = try FileManager.default.attributesOfItem(atPath: authPath)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(storedTokens()["access_token"] as? String == "new-access")
    }

    /// An `auth.json` that is a link to the login kept elsewhere stays that link:
    /// the file it points at takes the rotated login and keeps its mode.
    @Test func aLinkedAuthFileStaysALinkAndItsTargetKeepsItsMode() async throws {
        _ = makeAccount(secondsLeft: 60)
        let target = machine.root + "/elsewhere/auth.json"
        try FileManager.default.createDirectory(atPath: machine.root + "/elsewhere", withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: authPath, toPath: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
        try FileManager.default.createSymbolicLink(atPath: authPath, withDestinationPath: target)
        answerRefresh(Self.rotated)

        _ = await refresh()

        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: authPath)) == target)
        #expect(try FileManager.default.attributesOfItem(atPath: target)[.posixPermissions] as? Int == 0o600)
        #expect(storedTokens()["refresh_token"] as? String == "new-refresh")
        #expect(storedTokens()["account_id"] as? String == "acct-1")
        #expect(usageBearers == ["Bearer new-access"])
    }

    /// One home's entry the app cannot read in `rotation-lost.json` costs that
    /// home its record; another home's spent login is still never sent.
    @Test func aBrokenEntryInTheLostRotationsKeepsTheOtherHomesRecord() async throws {
        _ = makeAccount(secondsLeft: 60, refreshToken: "spent")
        answerRefresh(Self.rotated)
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        let record = """
        {
          "\(machine.path(".codex"))" : { "at" : "2026-12-01T09:00:00Z", "consumedRefreshSha256" : "\(LoginCopies.fingerprint("spent"))" },
          "\(machine.path(".codex-gone"))" : { "at" : "2026-12-01T09:00:00Z", "consumedRefreshSha256" : 3f2a }
        }
        """
        try Data(record.utf8).write(to: URL(fileURLWithPath: lostPath))

        let snapshot = await refresh()

        #expect(tokenRequests.isEmpty)
        #expect(snapshot.accounts.first?.problem == .loginExpired)
    }

    @Test func anAnswerWithoutARefreshTokenKeepsTheStoredOne() async {
        _ = makeAccount(secondsLeft: 60)
        answerRefresh(["access_token": "new-access"])

        _ = await refresh()

        #expect(storedTokens()["access_token"] as? String == "new-access")
        #expect(storedTokens()["refresh_token"] as? String == "old-refresh")
    }

    /// Only an id_token in the answer replaces the stored one.
    @Test func anAnswerWithoutAnIdTokenKeepsTheStoredOne() async throws {
        _ = makeAccount(secondsLeft: 60)
        let stored = try #require(storedTokens()["id_token"] as? String)
        answerRefresh(["access_token": "new-access", "refresh_token": "new-refresh"])

        _ = await refresh()

        #expect(storedTokens()["access_token"] as? String == "new-access")
        #expect(storedTokens()["id_token"] as? String == stored)
    }

    /// Codex rotated the login itself while our request was in flight: its token is
    /// the live one, nothing is lost and nobody is told to log in again.
    @Test func aRotationByCodexMeanwhileWinsAndItsTokenIsUsed() async {
        _ = makeAccount(secondsLeft: 60)
        answerRefresh(Self.rotated)
        let machine = machine
        machine.http.onSend { request in
            guard request.url.absoluteString == Self.tokenURL else { return }
            machine.writeJSON(Codex.auth(token: "codex-access", refreshToken: "rotated-by-codex", accountID: "acct-1"), to: machine.path(".codex/auth.json"))
        }

        let snapshot = await refresh()

        #expect(storedTokens()["refresh_token"] as? String == "rotated-by-codex")
        #expect(storedTokens()["access_token"] as? String == "codex-access")
        #expect(usageBearers == ["Bearer codex-access"])
        #expect(((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: lostPath)))) as? [String: Any])?.isEmpty ?? true)
        #expect(snapshot.accounts.first?.problem == nil)
        #expect(!machine.log.text.contains("codex login"))
    }

    @Test func aRotationThatCannotBeSavedLeavesOnlyFingerprintsAndReadsExpired() async throws {
        let oldAccess = makeAccount(secondsLeft: 60)
        answerRefresh(Self.rotated)
        let folder = machine.path(".codex")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        let snapshot = await refresh()

        let marker = try #require((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: lostPath)))) as? [String: Any])
        let entry = try #require(marker[folder] as? [String: Any])
        #expect(entry["consumedRefreshSha256"] as? String == Self.oldRefreshSHA)
        #expect(entry["newRefreshSha256"] as? String == Self.newRefreshSHA)
        #expect(entry["at"] as? String == "2026-12-01T09:14:03Z")
        #expect(Set(entry.keys) == ["at", "consumedRefreshSha256", "newRefreshSha256"])
        let raw = try String(contentsOfFile: lostPath, encoding: .utf8)
        for secret in ["old-refresh", "new-refresh", "new-access", "new-id", oldAccess] {
            #expect(!raw.contains(secret))
            #expect(!machine.log.text.contains(secret))
        }
        #expect(usageBearers.isEmpty)
        #expect(snapshot.accounts.first?.health(at: machine.clock.now()) == .loginExpired)
        #expect(machine.log.text.contains("codex login"))
    }

    @Test func anAuthFileUnreadableAtWriteBackIsALostRotationToo() async throws {
        _ = makeAccount(secondsLeft: 60)
        answerRefresh(Self.rotated)
        let machine = machine
        machine.http.onSend { request in
            guard request.url.absoluteString == Self.tokenURL else { return }
            try! "{ this is not json".write(toFile: machine.path(".codex/auth.json"), atomically: true, encoding: .utf8)
        }

        let snapshot = await refresh()

        #expect(FileManager.default.fileExists(atPath: lostPath))
        #expect(usageBearers.isEmpty)
        #expect(snapshot.accounts.first?.problem == .loginExpired)
    }

    @Test func aLaterRefreshDoesNotSpendTheDeadLoginAgain() async throws {
        _ = makeAccount(secondsLeft: 60)
        answerRefresh(Self.rotated)
        let folder = machine.path(".codex")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        let engine = UsageEngine(environment: machine.environment)
        _ = await engine.refresh()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)

        let snapshot = await engine.refresh()

        #expect(tokenRequests.count == 1)
        #expect(usageBearers.isEmpty)
        #expect(snapshot.accounts.first?.problem == .loginExpired)
    }

    /// With neither `auth.json` nor the app state folder taking a write, the
    /// token is never sent: it could not be recorded as sent first.
    @Test func aTokenThatCannotBeRecordedAsSentFirstIsNeverSent() async throws {
        _ = makeAccount(secondsLeft: 60)
        answerRefresh(Self.rotated)
        let folder = machine.path(".codex")
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        for locked in [folder, machine.state] { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked) }
        defer { for locked in [folder, machine.state] { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) } }

        _ = await refresh()
        let snapshot = await refresh()

        #expect(!FileManager.default.fileExists(atPath: lostPath))
        #expect(machine.log.text.contains("could not record the token refresh before sending it"))
        #expect(tokenRequests.isEmpty)
        #expect(snapshot.accounts.first?.problem == nil)
    }

    @Test func aNewLoginClearsTheLostRotation() async throws {
        _ = makeAccount(secondsLeft: 60)
        answerRefresh(Self.rotated)
        let folder = machine.path(".codex")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        let engine = UsageEngine(environment: machine.environment)
        _ = await engine.refresh()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        machine.makeCodexAccount(".codex", token: "relogged-access", refreshToken: "relogged-refresh", accountID: "acct-1")

        let snapshot = await engine.refresh()

        #expect(usageBearers == ["Bearer relogged-access"])
        #expect(snapshot.accounts.first?.problem == nil)
        let marker = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: lostPath)))) as? [String: Any]
        #expect(marker?[folder] == nil)
    }

    // MARK: Answers that give nothing to save

    @Test func anAnswerThatIsNotAnObjectFallsBackToTheExistingToken() async {
        let access = makeAccount(secondsLeft: 60)
        answerRefresh(["not", "a", "dict"])

        let snapshot = await refresh()

        #expect(usageBearers == ["Bearer \(access)"])
        #expect(storedTokens()["refresh_token"] as? String == "old-refresh")
        #expect(machine.log.text.contains("unexpected shape"))
        #expect(snapshot.accounts.first?.problem == nil)
    }

    /// Only HTTP 401 says the token itself is dead; any other refusal leaves it
    /// to be tried again.
    @Test func aFourHundredAnswerFallsBackToTheExistingTokenAndIsTriedAgain() async {
        let access = makeAccount(secondsLeft: 60)
        answerRefresh(["error": "invalid_grant"], status: 400)
        let engine = UsageEngine(environment: machine.environment)

        _ = await engine.refresh()
        _ = await engine.refresh()

        #expect(tokenRequests.count == 2)
        #expect(usageBearers == ["Bearer \(access)", "Bearer \(access)"])
        #expect(machine.writesUnderHome.isEmpty)
        #expect(((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: lostPath)))) as? [String: Any])?.isEmpty ?? true)
    }

    // MARK: A refresh token the server refuses (HTTP 401)

    static let refusal: [String: [String: String]] = ["error": ["code": "refresh_token_reused", "message": "already used"]]

    @Test func aRefusedRefreshTokenIsNeverSentAgainAndReadsExpired() async throws {
        let oldAccess = makeAccount(secondsLeft: 60)
        answerRefresh(Self.refusal, status: 401)
        let engine = UsageEngine(environment: machine.environment)

        _ = await engine.refresh()
        let snapshot = await engine.refresh()

        #expect(tokenRequests.count == 1)
        #expect(usageBearers.isEmpty)
        #expect(snapshot.accounts.first?.problem == .loginExpired)
        #expect(machine.writesUnderHome.isEmpty)
        let marker = try #require((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: lostPath)))) as? [String: Any])
        let entry = try #require(marker[machine.path(".codex")] as? [String: Any])
        #expect(entry["consumedRefreshSha256"] as? String == Self.oldRefreshSHA)
        #expect(entry["refusedStatus"] as? Int == 401)
        #expect(Set(entry.keys) == ["at", "consumedRefreshSha256", "refusedStatus"])
        let raw = try String(contentsOfFile: lostPath, encoding: .utf8)
        for secret in ["old-refresh", oldAccess] {
            #expect(!raw.contains(secret))
            #expect(!machine.log.text.contains(secret))
        }
        #expect(machine.log.text.contains("codex login"))
    }

    /// Codex rotated the login while ours was out, so the server refused the old
    /// token: the stored login is live and nothing goes on record.
    @Test func aRefusalAfterCodexRotatedMeanwhileUsesTheStoredLogin() async {
        _ = makeAccount(secondsLeft: 60)
        answerRefresh(Self.refusal, status: 401)
        let machine = machine
        machine.http.onSend { request in
            guard request.url.absoluteString == Self.tokenURL else { return }
            machine.writeJSON(Codex.auth(token: "codex-access", refreshToken: "rotated-by-codex", accountID: "acct-1"), to: machine.path(".codex/auth.json"))
        }

        let snapshot = await refresh()

        #expect(usageBearers == ["Bearer codex-access"])
        #expect(snapshot.accounts.first?.problem == nil)
        #expect(((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: lostPath)))) as? [String: Any])?.isEmpty ?? true)
        #expect(!machine.log.text.contains("codex login"))
    }

    // MARK: Copies

    @Test func twoCopiesOfOneLoginAreNeverRefreshed() async {
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
        _ = makeAccount(".codex", secondsLeft: -60, refreshToken: "shared-refresh")
        _ = makeAccount(".codex-backup", secondsLeft: -60, refreshToken: "shared-refresh")
        answerRefresh(Self.rotated)

        let snapshot = await refresh()

        #expect(snapshot.accounts.map(\.isCopy) == [true, true])
        #expect(tokenRequests.isEmpty)
        #expect(machine.writesUnderHome.isEmpty)
    }
}
