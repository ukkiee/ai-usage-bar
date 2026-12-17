import CryptoKit
import Foundation
import Testing
@testable import UsageCore

/// One Mac in a Login Sync test: a fake machine of its own with one Codex login
/// in `~/.codex`. Macs share iCloud Drive through `send(to:)`, which copies this
/// Mac's Login Sync file into another's drive, as iCloud would.
final class SyncMac: @unchecked Sendable {
    static let tokenURL = "https://auth.openai.com/oauth/token"
    let machine: FakeMachine
    let engine: UsageEngine

    init(uuid: String, name: String) {
        machine = FakeMachine()
        machine.mac = FakeMac(uuid: uuid, name: name)
        engine = UsageEngine(environment: machine.environment)
        machine.http.reply(to: Codex.usageURL, body: Fixture.capturedBody("codex-usage-1.json"))
    }

    var macID: String { MacTotalsMac.this(machine.environment)!.id }
    var home: String { machine.path(".codex") }
    var now: Double { machine.clock.now().timeIntervalSince1970 }
    var syncFile: String { LoginSyncKeeper.folder(machine.cloud) + "/" + macID + ".json" }

    static func idToken(user: String = "user-1", workspace: String = "ws-1") -> String {
        func part(_ object: [String: Any]) -> String {
            try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return part(["alg": "none"]) + "." + part(["https://api.openai.com/auth": ["chatgpt_user_id": user, "chatgpt_account_id": workspace]]) + ".sig"
    }

    /// The login in `~/.codex`, its access token expiring `daysLeft` from now.
    func login(refresh: String, daysLeft: Double, user: String = "user-1") {
        var auth = Codex.auth(token: Codex.jwt(exp: now + daysLeft * 86_400, tag: refresh), refreshToken: refresh, accountID: "acct-1")
        var tokens = auth["tokens"] as! [String: Any]
        tokens["id_token"] = Self.idToken(user: user)
        auth["tokens"] = tokens
        auth["last_refresh"] = "2026-11-30T04:18:57.883318Z"
        try! FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        machine.writeJSON(auth, to: home + "/auth.json")
    }

    func turnOn(key: LoginSyncKey, receives: Bool = false) throws {
        try LoginSyncKeyStore(environment: machine.environment).save(key)
        let home = home
        _ = try SettingsStore(environment: machine.environment).update {
            $0.macTotals = true
            $0.codexLoginSync = true
            $0.accounts[home, default: AccountSettings()].receivesLogin = receives
        }
    }

    /// The token endpoint answers with a new login, refresh token `refresh`.
    func answerRefresh(_ refresh: String) {
        let body = ["access_token": Codex.jwt(exp: now + 10 * 86_400, tag: refresh), "refresh_token": refresh, "id_token": Self.idToken()]
        machine.http.reply(to: Self.tokenURL, body: Fixture.body(body))
    }

    @discardableResult
    func round() async -> Snapshot {
        await engine.refresh()
        return await engine.waitForLoginSync()
    }

    func send(to other: SyncMac) {
        guard let data = machine.cloud.file(atPath: syncFile) else { return }
        other.machine.cloud.put(data, atPath: LoginSyncKeeper.folder(other.machine.cloud) + "/" + macID + ".json")
    }

    func advance(minutes: Double) { machine.clock.advance(by: minutes * 60) }

    var tokenRequests: Int { machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.count }
    var storedAuth: [String: Any] { try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: home + "/auth.json"))) as! [String: Any] }
    var storedRefresh: String? { (storedAuth["tokens"] as? [String: Any])?["refresh_token"] as? String }

    var record: LoginSyncRecord? {
        guard let data = machine.cloud.file(atPath: syncFile), case .record(let record) = LoginSyncCoding.decode(data) else { return nil }
        return record
    }

    func standing(_ snapshot: Snapshot) -> LoginSyncStanding? {
        snapshot.accounts.first { $0.home == home }?.loginSync
    }

    /// "iCloud Sync" on and no key put in; `key` left in the key file from before.
    func detectOnly(keyLeft key: LoginSyncKey? = nil) throws {
        if let key { try LoginSyncKeyStore(environment: machine.environment).save(key) }
        _ = try SettingsStore(environment: machine.environment).update {
            $0.macTotals = true
            $0.codexLoginSync = false
        }
    }

    /// This Mac's file as JSON, to see which keys it holds at all.
    var rawFile: [String: Any]? {
        machine.cloud.file(atPath: syncFile).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The fields of a login entry written without a key (ADR 0006).
    static let fingerprintFields = ["accessExpiresAt", "head", "identity", "lineage", "receives"]

    /// This Mac renewed r1 to r2, and `other`'s file, sealed with `key`, still
    /// holds r1: with a key, this Mac would seal its login for it.
    func holdLoginAhead(of other: SyncMac, key: LoginSyncKey) throws {
        let identity = LoginIdentity.codex(idToken: Self.idToken())!
        _ = LoginLineage(environment: machine.environment).observe(home: home, identity: identity, head: sha("r1"))
        login(refresh: "r2", daysLeft: 8)
        let behind = LoginSyncRecord(
            macID: other.macID, macName: "노트북", writtenAt: machine.clock.now(), keyCheck: key.check,
            logins: [LoginSyncEntry(identity: identity, receives: true, head: sha("r1"), lineage: [], accessExpiresAt: nil, sealed: nil)]
        )
        machine.cloud.put(try LoginSyncCoding.encode(behind), atPath: LoginSyncKeeper.folder(machine.cloud) + "/" + other.macID + ".json")
    }
}

func sha(_ text: String) -> String { LoginCopies.fingerprint(text) }

/// Login Sync (ADR 0006): a Codex login kept in step between Macs through iCloud
/// Drive, so a renewal on one Mac never leaves the other holding a spent token.
@Suite(.serialized) struct LoginSyncTests {
    let key = LoginSyncKey.generate()
    let source = SyncMac(uuid: "AAAAAAAA-0000-0000-0000-000000000001", name: "책상 Mac")
    let receiver = SyncMac(uuid: "BBBBBBBB-0000-0000-0000-000000000002", name: "노트북")

    /// Rounds five minutes apart on both Macs, each Mac's file sent to the other after its round.
    func rounds(_ count: Int, until done: () -> Bool = { false }) async {
        for _ in 0..<count {
            source.advance(minutes: 5)
            receiver.advance(minutes: 5)
            await source.round()
            await receiver.round()
            source.send(to: receiver)
            receiver.send(to: source)
            if done() { return }
        }
    }

    // MARK: Renewal and taking

    @Test func theSourceRenewsAFiveDayLoginAndTheReceiverTakesIt() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.turnOn(key: key)
        try receiver.turnOn(key: key, receives: true)
        source.answerRefresh("r2")
        let before = receiver.storedAuth

        await rounds(20) { receiver.storedRefresh == "r2" }

        #expect(source.tokenRequests == 1)
        #expect(receiver.tokenRequests == 0)
        #expect(receiver.storedRefresh == "r2")
        let after = receiver.storedAuth
        let taken = try #require(after["tokens"] as? [String: Any])
        let renewed = try #require(source.storedAuth["tokens"] as? [String: Any])
        #expect(taken["access_token"] as? String == renewed["access_token"] as? String)
        #expect(taken["id_token"] as? String == renewed["id_token"] as? String)
        #expect(after["last_refresh"] as? String == source.storedAuth["last_refresh"] as? String)
        // Every field but the tokens a login carries stays as it was.
        #expect(after["auth_mode"] as? String == before["auth_mode"] as? String)
        #expect(after.keys.sorted() == before.keys.sorted())
        let kept = try #require(before["tokens"] as? [String: Any])
        #expect(taken["login_owner_id"] as? String == kept["login_owner_id"] as? String)
        #expect(taken.keys.sorted() == kept.keys.sorted())
    }

    @Test func aSealedLoginLeavesICloudOnceTheReceiverHasIt() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.turnOn(key: key)
        try receiver.turnOn(key: key, receives: true)
        source.answerRefresh("r2")
        var sealedSeen = false

        await rounds(20) {
            if source.record?.logins.first?.sealed != nil { sealedSeen = true }
            return receiver.storedRefresh == "r2"
        }
        await rounds(2)

        #expect(sealedSeen)
        let entry = try #require(source.record?.logins.first)
        #expect(entry.head == sha("r2"))
        #expect(entry.sealed == nil)
        #expect(receiver.standing(await receiver.round()) == .shared(macs: ["책상 Mac"], behind: 0))
    }

    /// The receiver was off while the source renewed: the first round after it
    /// starts reads the other Macs' files before its credential step, so it
    /// takes the login before anything could present the spent one.
    /// Not receiving, its expired token would otherwise be renewed at once.
    @Test(arguments: [true, false])
    func aMacThatWasOffTakesTheLoginInItsFirstRound(receives: Bool) async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.turnOn(key: key)
        try receiver.turnOn(key: key, receives: receives)
        await receiver.round()
        receiver.send(to: source)
        source.answerRefresh("r2")
        for _ in 0..<13 {
            source.advance(minutes: 5)
            await source.round()
        }
        #expect(source.storedRefresh == "r2")
        await source.round()
        source.send(to: receiver)
        let wakeUp = UsageEngine(environment: receiver.machine.environment)
        receiver.advance(minutes: 6 * 24 * 60)

        await wakeUp.refresh()

        #expect(receiver.storedRefresh == "r2")
        #expect(receiver.tokenRequests == 0)
    }

    @Test func aSharedLoginIsNotRenewedEarlyInTheFirstHourOfARun() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.turnOn(key: key)
        try receiver.turnOn(key: key, receives: true)
        source.answerRefresh("r2")

        await rounds(11)

        #expect(source.tokenRequests == 0)
    }

    @Test func aGapInTheRoundsStartsTheQuietHourAgain() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.turnOn(key: key)
        try receiver.turnOn(key: key, receives: true)
        source.answerRefresh("r2")
        await rounds(10)
        // Asleep for 20 minutes: what the other Mac did meanwhile is not known.
        source.advance(minutes: 20)
        receiver.advance(minutes: 20)

        await rounds(5)

        #expect(source.tokenRequests == 0)
    }

    @Test func theReceiverDoesNotRenewWhileTheSourceHasDaysToDoIt() async throws {
        source.login(refresh: "r1", daysLeft: 2.5)
        receiver.login(refresh: "r1", daysLeft: 2.5)
        try receiver.turnOn(key: key, receives: true)
        try source.turnOn(key: key)
        // The source is off: its file stays as it last wrote it.
        await source.round()
        source.send(to: receiver)
        receiver.answerRefresh("r2")

        for _ in 0..<15 {
            receiver.advance(minutes: 5)
            await receiver.round()
        }

        #expect(receiver.tokenRequests == 0)
    }

    @Test func theReceiverRenewsAtTwoDaysLeftWhenTheSourceHasNot() async throws {
        source.login(refresh: "r1", daysLeft: 1.9)
        receiver.login(refresh: "r1", daysLeft: 1.9)
        try receiver.turnOn(key: key, receives: true)
        try source.turnOn(key: key)
        await source.round()
        source.send(to: receiver)
        receiver.answerRefresh("r2")

        for _ in 0..<15 {
            receiver.advance(minutes: 5)
            await receiver.round()
        }

        #expect(receiver.tokenRequests == 1)
        #expect(receiver.storedRefresh == "r2")
    }

    @Test func theMacTheReceiverRenewedForTakesItsLoginBack() async throws {
        source.login(refresh: "r1", daysLeft: 1.9)
        receiver.login(refresh: "r1", daysLeft: 1.9)
        try receiver.turnOn(key: key, receives: true)
        try source.turnOn(key: key)
        await source.round()
        source.send(to: receiver)
        receiver.answerRefresh("r2")
        for _ in 0..<15 {
            receiver.advance(minutes: 5)
            await receiver.round()
        }
        #expect(receiver.storedRefresh == "r2")
        source.answerRefresh("never")

        await rounds(4) { source.storedRefresh == "r2" }

        #expect(source.storedRefresh == "r2")
        #expect(source.tokenRequests == 0)
    }

    /// The other Mac seals with another key, so it could not take a login
    /// renewed here: the source waits for Codex's own five minutes.
    @Test func theSourceDoesNotRenewEarlyForAMacWithAnotherKey() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.turnOn(key: key)
        try receiver.turnOn(key: LoginSyncKey.generate(), receives: true)
        source.answerRefresh("r2")

        await rounds(20)

        #expect(source.tokenRequests == 0)
        #expect(receiver.tokenRequests == 0)
        #expect(source.standing(await source.round()) == .shared(macs: ["노트북"], behind: 0))
    }

    /// Two Macs receive, and the source is off past their two days: one of
    /// them renews, and the other takes its login instead of renewing too.
    @Test func ofTwoReceivingMacsOneRenews() async throws {
        let other = SyncMac(uuid: "CCCCCCCC-0000-0000-0000-000000000003", name: "작은 Mac")
        let receiving = [receiver, other]
        source.login(refresh: "r1", daysLeft: 1.9)
        for mac in receiving { mac.login(refresh: "r1", daysLeft: 1.9) }
        try source.turnOn(key: key)
        for mac in receiving { try mac.turnOn(key: key, receives: true) }
        await source.round()
        for mac in receiving { source.send(to: mac) }
        receiver.answerRefresh("r2")
        other.answerRefresh("r2b")

        for _ in 0..<24 {
            for mac in receiving {
                mac.advance(minutes: 5)
                await mac.round()
            }
            receiver.send(to: other)
            other.send(to: receiver)
        }

        #expect(receiver.tokenRequests + other.tokenRequests == 1)
        #expect(receiver.storedRefresh == other.storedRefresh)
    }

    // MARK: A spent token is never sent

    /// The other Mac renewed and its file says so, but its login does not open
    /// here (another key): the token here is spent, so nothing is sent, even
    /// with the access token about to expire.
    @Test func aMacBehindNeverSendsItsSpentToken() async throws {
        receiver.login(refresh: "r1", daysLeft: 10 / 1440)
        try receiver.turnOn(key: key)
        receiver.answerRefresh("r2")
        let ahead = LoginSyncRecord(
            macID: source.macID, macName: "책상 Mac", writtenAt: receiver.machine.clock.now(), keyCheck: LoginSyncKey.generate().check,
            logins: [LoginSyncEntry(identity: LoginIdentity.codex(idToken: SyncMac.idToken())!, receives: false, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: nil, sealed: nil)]
        )
        receiver.machine.cloud.put(try LoginSyncCoding.encode(ahead), atPath: LoginSyncKeeper.folder(receiver.machine.cloud) + "/" + source.macID + ".json")
        await receiver.round()
        receiver.advance(minutes: 6)

        let snapshot = await receiver.round()

        #expect(receiver.tokenRequests == 0)
        #expect(receiver.storedRefresh == "r1")
        #expect(receiver.standing(snapshot) == .behind(macID: source.macID, macName: "책상 Mac"))
    }

    @Test func aLoginOfAnotherAccountIsNeverMatched() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5, user: "user-2")
        try source.turnOn(key: key)
        try receiver.turnOn(key: key, receives: true)

        await rounds(2)

        #expect(receiver.standing(await receiver.round()) == .alone)
    }

    @Test func aMacGoneForAMonthGetsNoSealedLogin() async throws {
        source.login(refresh: "r2", daysLeft: 8)
        try source.turnOn(key: key)
        let identity = LoginIdentity.codex(idToken: SyncMac.idToken())!
        let gone = LoginSyncRecord(
            macID: receiver.macID, macName: "노트북", writtenAt: source.machine.clock.now().addingTimeInterval(-31 * 86_400), keyCheck: key.check,
            logins: [LoginSyncEntry(identity: identity, receives: true, head: sha("r1"), lineage: [], accessExpiresAt: nil, sealed: nil)]
        )
        source.machine.cloud.put(try LoginSyncCoding.encode(gone), atPath: LoginSyncKeeper.folder(source.machine.cloud) + "/" + receiver.macID + ".json")
        _ = LoginLineage(environment: source.machine.environment).observe(home: source.home, identity: identity, head: sha("r1"))

        await source.round()
        await source.round()

        #expect(source.record?.logins.first?.head == sha("r2"))
        #expect(source.record?.logins.first?.sealed == nil)
    }

    // MARK: Off

    /// The consent taken back takes the key check and the sealed login out of
    /// this Mac's file, and leaves the fingerprints while iCloud Sync is on.
    @Test func turningItOffLeavesTheFingerprintsAlone() async throws {
        try source.holdLoginAhead(of: receiver, key: key)
        try source.turnOn(key: key)
        await source.round()
        await source.round()
        #expect(source.record?.logins.first?.sealed != nil)

        _ = try SettingsStore(environment: source.machine.environment).update { $0.codexLoginSync = false }
        _ = await source.engine.settingsChanged()
        let snapshot = await source.engine.waitForLoginSync()

        let file = try #require(source.rawFile)
        #expect(file["keyCheck"] == nil)
        let logins = try #require(file["logins"] as? [[String: Any]])
        #expect(logins.map { $0.keys.sorted() } == [SyncMac.fingerprintFields])
        // The key file is still there, seen and not used.
        #expect(snapshot.loginSync?.key == .unused)
    }

    @Test(arguments: [true, false])
    func turningICloudSyncOffDeletesThisMacsFile(sharing: Bool) async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        if sharing { try source.turnOn(key: key) } else { try source.detectOnly() }
        await source.round()
        #expect(source.record != nil)

        _ = try SettingsStore(environment: source.machine.environment).update { $0.macTotals = false }
        _ = await source.engine.settingsChanged()
        let snapshot = await source.engine.waitForLoginSync()

        #expect(source.machine.cloud.file(atPath: source.syncFile) == nil)
        #expect(snapshot.loginSync == nil)
    }

    @Test func withoutMacTotalsNothingTouchesTheLoginSyncFolder() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        try source.turnOn(key: key)
        _ = try SettingsStore(environment: source.machine.environment).update { $0.macTotals = false }

        let snapshot = await source.round()

        #expect(!source.machine.cloud.calls.contains { $0.contains(LoginSyncKeeper.folderName) })
        #expect(snapshot.loginSync == nil)
    }

    @Test func withoutAKeyTheFileHoldsFingerprintsOnly() async throws {
        try source.holdLoginAhead(of: receiver, key: key)
        _ = try SettingsStore(environment: source.machine.environment).update {
            $0.macTotals = true
            $0.codexLoginSync = true
        }

        await source.round()
        let snapshot = await source.round()

        #expect(snapshot.loginSync?.key == .missing)
        #expect(source.standing(snapshot) == .shared(macs: ["노트북"], behind: 1))
        let file = try #require(source.rawFile)
        #expect(file["keyCheck"] == nil)
        let logins = try #require(file["logins"] as? [[String: Any]])
        #expect(logins.map { $0.keys.sorted() } == [SyncMac.fingerprintFields])
    }

    @Test func aSharedLoginIsRemovedWithoutSigningOut() {
        var account = AccountSnapshot(provider: .codex, home: source.home, name: "Codex", isDefault: false)
        account.loginSync = .shared(macs: ["노트북"], behind: 0)

        let removal = AccountRemoval(environment: source.machine.environment)
        #expect(removal.treatsAsCopy(account))
        #expect(removal.confirmation(for: account).note.hasPrefix(RemovalConfirmation.sharedNote))
        #expect(!removal.confirmation(for: account).signsOut)
    }
}

/// The pieces of Login Sync on their own: the key, the seal, the file format,
/// the lineage and where a login stands.
@Suite struct LoginSyncPartsTests {
    let machine = FakeMachine()
    let identity = LoginIdentity.codex(idToken: SyncMac.idToken())!
    let macID = "0123456789abcdef"

    @Test func aKeyReadsBackFromItsTextWithSpacesAndBreaks() throws {
        let key = LoginSyncKey.generate()
        let text = key.text
        let pasted = " " + text.prefix(10) + "\n" + text.dropFirst(10) + "  "

        #expect(text.hasPrefix("AUB1-"))
        #expect(LoginSyncKey(text: text) == key)
        #expect(LoginSyncKey(text: String(pasted)) == key)
    }

    @Test(arguments: ["", "AUB1-", "AUB2-AAAA", "AUB1-abc", "AUB1-" + String(repeating: "A", count: 42) + "!"])
    func aTextThatIsNotAKeyIsRefused(_ text: String) {
        #expect(LoginSyncKey(text: text) == nil)
    }

    @Test func twoKeysHaveDifferentChecks() {
        #expect(LoginSyncKey.generate().check != LoginSyncKey.generate().check)
    }

    @Test func theKeyFileIsOwnerOnly() throws {
        let key = LoginSyncKey.generate()
        let store = LoginSyncKeyStore(environment: machine.environment)

        try store.save(key)

        #expect(store.load() == .key(key))
        let mode = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aKeyFileThatIsNotAKeyIsUnreadable() throws {
        let store = LoginSyncKeyStore(environment: machine.environment)
        try FileManager.default.createDirectory(atPath: machine.state, withIntermediateDirectories: true)
        try Data("not a key".utf8).write(to: URL(fileURLWithPath: store.path))

        #expect(store.load() == .unreadable)
    }

    var login: SealedLogin {
        SealedLogin(tokens: ["access_token": "a", "refresh_token": "r2", "id_token": SyncMac.idToken(), "account_id": "acct-1", "last_refresh": "2026-12-01T00:00:00Z"])!
    }

    @Test func aSealedLoginOpensWithTheKeyForItsOwnEntryOnly() throws {
        let key = LoginSyncKey.generate()
        let sealed = try LoginSeal.seal(login, key: key, macID: macID, identity: identity, head: sha("r2"))

        #expect(LoginSeal.open(sealed, key: key, macID: macID, identity: identity, head: sha("r2")) == login)
        #expect(LoginSeal.open(sealed, key: LoginSyncKey.generate(), macID: macID, identity: identity, head: sha("r2")) == nil)
        #expect(LoginSeal.open(sealed, key: key, macID: "fedcba9876543210", identity: identity, head: sha("r2")) == nil)
        #expect(LoginSeal.open(sealed, key: key, macID: macID, identity: sha("other"), head: sha("r2")) == nil)
    }

    @Test func aSealedLoginWhoseTokenIsNotItsHeadIsRefused() throws {
        let key = LoginSyncKey.generate()
        let sealed = try LoginSeal.seal(login, key: key, macID: macID, identity: identity, head: sha("r3"))

        #expect(LoginSeal.open(sealed, key: key, macID: macID, identity: identity, head: sha("r3")) == nil)
    }

    @Test func aRecordReadsBackAsWritten() throws {
        let record = LoginSyncRecord(
            macID: macID, macName: "책상 Mac", writtenAt: Date(timeIntervalSince1970: 1_796_116_443), keyCheck: "0123456789abcdef",
            logins: [LoginSyncEntry(identity: identity, receives: true, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: Date(timeIntervalSince1970: 1_796_200_000), sealed: "c2VhbGVk")]
        )

        #expect(LoginSyncCoding.decode(try LoginSyncCoding.encode(record)) == .record(record))
    }

    @Test func aRecordWithABadFingerprintIsUnreadableWhole() throws {
        let record = LoginSyncRecord(
            macID: macID, macName: "책상 Mac", writtenAt: Date(timeIntervalSince1970: 1_796_116_443), keyCheck: "0123456789abcdef",
            logins: [LoginSyncEntry(identity: identity, receives: false, head: "r2", lineage: [], accessExpiresAt: nil, sealed: nil)]
        )

        guard case .unreadable = LoginSyncCoding.decode(try LoginSyncCoding.encode(record)) else {
            Issue.record("read a record whose head is not a fingerprint")
            return
        }
    }

    @Test func aNewerFormatIsToldApart() {
        #expect(LoginSyncCoding.decode(Data(#"{"format":2}"#.utf8)) == .newerFormat)
    }

    // MARK: Lineage

    @Test func aChangedHeadGoesToTheLineage() {
        let lineage = LoginLineage(environment: machine.environment)
        _ = lineage.observe(home: "/h", identity: identity, head: sha("r1"))
        _ = lineage.observe(home: "/h", identity: identity, head: sha("r2"))

        let line = lineage.observe(home: "/h", identity: identity, head: sha("r3"))

        #expect(line == LoginLineage.Line(identity: identity, head: sha("r3"), lineage: [sha("r1"), sha("r2")]))
    }

    @Test func anotherAccountStartsALineOfItsOwn() {
        let lineage = LoginLineage(environment: machine.environment)
        _ = lineage.observe(home: "/h", identity: identity, head: sha("r1"))

        let line = lineage.observe(home: "/h", identity: sha("someone else"), head: sha("r2"))

        #expect(line?.lineage == [])
    }

    @Test func theLineageKeepsItsLastTwenty() {
        let lineage = LoginLineage(environment: machine.environment)
        var line: LoginLineage.Line?
        for index in 0...25 { line = lineage.observe(home: "/h", identity: identity, head: sha("r\(index)")) }

        #expect(line?.lineage.count == LoginSyncCoding.longestLineage)
        #expect(line?.lineage.first == sha("r5"))
        #expect(line?.lineage.last == sha("r24"))
    }

    // MARK: Standing

    func other(_ id: String, head: String, lineage: [String], identity: String? = nil) -> LoginSyncRecord {
        LoginSyncRecord(macID: id, macName: id, writtenAt: Date(), keyCheck: "0123456789abcdef",
                        logins: [LoginSyncEntry(identity: identity ?? self.identity, receives: false, head: sha(head), lineage: lineage.map(sha), accessExpiresAt: nil, sealed: nil)])
    }

    var mine: LoginLineage.Line { LoginLineage.Line(identity: identity, head: sha("r2"), lineage: [sha("r1")]) }

    @Test func standingAgainstTheOtherMacs() {
        #expect(LoginSyncPlan.standing(of: mine, among: []).standing == .alone)
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r2", lineage: ["r1"])]).standing == .shared(macs: ["1111111111111111"], behind: 0))
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r1", lineage: [])]).standing == .shared(macs: ["1111111111111111"], behind: 1))
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r3", lineage: ["r1", "r2"])]).standing == .behind(macID: "1111111111111111", macName: "1111111111111111"))
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r2b", lineage: ["r1"])]).standing == .split)
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r3", lineage: ["r2"], identity: sha("someone else"))]).standing == .alone)
    }

    @Test func aMacBehindTakesFromTheMacFurthestAhead() {
        let near = other("1111111111111111", head: "r3", lineage: ["r1", "r2"])
        let far = other("2222222222222222", head: "r4", lineage: ["r1", "r2", "r3"])

        let (standing, source) = LoginSyncPlan.standing(of: mine, among: [near, far])

        #expect(standing == .behind(macID: "2222222222222222", macName: "2222222222222222"))
        #expect(source?.entry.head == sha("r4"))
    }

    @Test func howEarlyALoginIsRenewed() {
        let me = LoginSyncPlan.ThisMac(id: "0000000000000000", keyCheck: "0123456789abcdef")
        let shared = LoginSyncStanding.shared(macs: ["1111111111111111"], behind: 0)
        func margin(_ standing: LoginSyncStanding, receives: Bool, settled: Bool) -> TimeInterval? {
            let holders: [String: String?] = standing == shared ? ["1111111111111111": me.keyCheck] : [:]
            let survey = LoginSyncPlan.Survey(standing: standing, source: nil, holderKeys: holders, receivers: [])
            return LoginSyncPlan.refreshMargin(survey, mac: me, receives: receives, settled: settled, expiresIn: 1.9 * 86_400)
        }
        #expect(margin(.alone, receives: false, settled: true) == CodexTokenRefresh.margin)
        #expect(margin(shared, receives: false, settled: true) == LoginSyncPlan.sourceMargin)
        #expect(margin(shared, receives: true, settled: true) == LoginSyncPlan.receiverMargin)
        #expect(margin(shared, receives: false, settled: false) == CodexTokenRefresh.margin)
        #expect(margin(shared, receives: true, settled: false) == nil)
        #expect(margin(.behind(macID: "", macName: ""), receives: false, settled: true) == nil)
        #expect(margin(.split, receives: false, settled: true) == nil)
        #expect(LoginSyncPlan.notEarly(receives: true) == nil)
    }

    // MARK: Who renews early

    func holder(_ id: String, keyCheck: String? = "0123456789abcdef", receives: Bool = false, head: String = "r2", lineage: [String] = ["r1"], identity: String? = nil) -> LoginSyncRecord {
        LoginSyncRecord(macID: id, macName: id, writtenAt: Date(), keyCheck: keyCheck,
                        logins: [LoginSyncEntry(identity: identity ?? self.identity, receives: receives, head: sha(head), lineage: lineage.map(sha), accessExpiresAt: nil, sealed: nil)])
    }

    func earlyMargin(_ me: LoginSyncPlan.ThisMac, among others: [LoginSyncRecord], receives: Bool, daysLeft: Double) -> TimeInterval? {
        LoginSyncPlan.refreshMargin(LoginSyncPlan.survey(of: mine, among: others), mac: me, receives: receives, settled: true, expiresIn: daysLeft * 86_400)
    }

    /// A Mac with another key cannot take the login renewed here, so renewing
    /// days early would leave it holding a spent token. One such Mac among the
    /// holders is enough to renew as without Login Sync.
    @Test(arguments: [false, true])
    func noEarlyRenewalWhileAMacHoldingTheLoginHasAnotherKey(receives: Bool) {
        let me = LoginSyncPlan.ThisMac(id: "0000000000000000", keyCheck: "0123456789abcdef")
        let sameKey = holder("1111111111111111")
        let otherKey = "fedcba9876543210"
        let withoutLoginSync = receives ? nil : CodexTokenRefresh.margin

        #expect(earlyMargin(me, among: [sameKey, holder("2222222222222222", keyCheck: otherKey)], receives: receives, daysLeft: 1.9) == withoutLoginSync)
        // Behind this Mac, it holds the login all the same.
        #expect(earlyMargin(me, among: [sameKey, holder("2222222222222222", keyCheck: otherKey, head: "r1", lineage: [])], receives: receives, daysLeft: 1.9) == withoutLoginSync)

        let early = earlyMargin(me, among: [sameKey, holder("2222222222222222")], receives: receives, daysLeft: 1.9)
        #expect(early == (receives ? 2 * 86_400.0 : 5 * 86_400.0))
        // A Mac that uses no key cannot take the login either.
        #expect(earlyMargin(me, among: [sameKey, holder("2222222222222222", keyCheck: nil)], receives: receives, daysLeft: 1.9) == withoutLoginSync)
        // A Mac with another key that holds another account's login is no holder.
        #expect(earlyMargin(me, among: [sameKey, holder("2222222222222222", keyCheck: otherKey, identity: sha("someone else"))], receives: receives, daysLeft: 1.9) == early)
    }

    /// Copies expire at the same moment. With the source off, the receiving
    /// Macs must never be free to renew at once, or both spend one token and
    /// the login splits. Each Mac decides from the other Macs' files alone.
    @Test(arguments: [2, 3])
    func receivingMacsRenewOneAtATime(count: Int) {
        let ids = (1...count).map { String(repeating: String($0), count: 16) }
        let records = ids.map { holder($0, receives: true) }
        let step: TimeInterval = 5 * 60
        let times = stride(from: 3 * 86_400, through: 0, by: -step).map { $0 }
        var turns: [String: [TimeInterval]] = [:]
        for left in times {
            var free: [String] = []
            for id in ids {
                let me = LoginSyncPlan.ThisMac(id: id, keyCheck: "0123456789abcdef")
                guard let margin = earlyMargin(me, among: records.filter { $0.macID != id }, receives: true, daysLeft: left / 86_400), left <= margin else { continue }
                free.append(id)
            }
            #expect(free.count <= 1, "\(free) free to renew with \(left / 3600) hours left")
            for id in free { turns[id, default: []].append(left) }
        }
        // Every Mac gets a turn, lowest mac id first.
        let spans = ids.map { id in turns[id].map { (first: $0.max()!, last: $0.min()!) } }
        #expect(spans.allSatisfy { $0 != nil })
        let ordered = spans.compactMap { $0 }
        #expect(ordered.count == count)
        // A login renewed at the end of one turn has hours, not minutes, to
        // reach the next Mac (a round or two plus iCloud's delay), and the last
        // turn ends hours before Codex's own five minutes.
        for (earlier, later) in zip(ordered, ordered.dropFirst()) {
            #expect(earlier.last - later.first >= 60 * 60)
        }
        #expect((ordered.last?.last ?? 0) >= 60 * 60)
    }
}
