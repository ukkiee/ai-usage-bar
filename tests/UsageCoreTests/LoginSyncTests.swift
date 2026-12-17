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
    var ringPath: String { LoginKeyRing(environment: machine.environment).path }
    var hasRing: Bool { FileManager.default.fileExists(atPath: ringPath) }

    static func idToken(user: String = "user-1", workspace: String = "ws-1") -> String {
        func part(_ object: [String: Any]) -> String {
            try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return part(["alg": "none"]) + "." + part(["https://api.openai.com/auth": ["chatgpt_user_id": user, "chatgpt_account_id": workspace]]) + ".sig"
    }

    static let identity = LoginIdentity.codex(idToken: idToken())!

    /// The login in `~/<folder>`, its access token expiring `daysLeft` from now.
    /// Called again, it is Codex renewing the login on its own.
    func login(refresh: String, daysLeft: Double, user: String = "user-1", folder: String = ".codex") {
        let home = machine.path(folder)
        var auth = Codex.auth(token: Codex.jwt(exp: now + daysLeft * 86_400, tag: refresh), refreshToken: refresh, accountID: "acct-1")
        var tokens = auth["tokens"] as! [String: Any]
        tokens["id_token"] = Self.idToken(user: user)
        auth["tokens"] = tokens
        auth["last_refresh"] = "2026-11-30T04:18:57.883318Z"
        try! FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        machine.writeJSON(auth, to: home + "/auth.json")
    }

    /// "iCloud Sync" on, nothing pressed.
    func iCloudSync() throws {
        _ = try SettingsStore(environment: machine.environment).update { $0.macTotals = true }
    }

    /// "Sync" pressed here, as the button does.
    func pressSync() throws {
        try iCloudSync()
        _ = try LoginSyncConsent(environment: machine.environment).press(true, identities: [SyncMac.identity], settings: SettingsStore(environment: machine.environment))
    }

    /// "Stop Syncing", taken up at once.
    @discardableResult
    func stopSync() async throws -> Snapshot {
        _ = try LoginSyncConsent(environment: machine.environment).press(false, identities: [SyncMac.identity], settings: SettingsStore(environment: machine.environment))
        _ = await engine.settingsChanged()
        return await engine.waitForLoginSync()
    }

    /// The consent kept here for `SyncMac.identity`'s login.
    enum KeptConsent: Equatable { case none, mark(LoginSyncConsentMark), unreadable }

    var consent: KeptConsent {
        switch LoginSyncConsent(environment: machine.environment).load() {
        case .none: .none
        case .unreadable: .unreadable
        case .kept(let kept): kept.logins[Self.identity].map { .mark($0) } ?? .none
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

    /// Another Mac's file, as iCloud would bring it.
    func put(_ record: LoginSyncRecord) throws {
        machine.cloud.put(try LoginSyncCoding.encode(record), atPath: LoginSyncKeeper.folder(machine.cloud) + "/" + record.macID + ".json")
    }

    func putRaw(_ json: String, macID: String) {
        machine.cloud.put(Data(json.utf8), atPath: LoginSyncKeeper.folder(machine.cloud) + "/" + macID + ".json")
    }

    func advance(minutes: Double) { machine.clock.advance(by: minutes * 60) }

    var tokenRequests: Int { machine.http.requests.filter { $0.url.absoluteString == Self.tokenURL }.count }
    var storedAuth: [String: Any] { try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: home + "/auth.json"))) as! [String: Any] }
    var storedRefresh: String? { (storedAuth["tokens"] as? [String: Any])?["refresh_token"] as? String }

    var record: LoginSyncRecord? {
        guard let data = machine.cloud.file(atPath: syncFile), case .record(let record) = LoginSyncCoding.decode(data, now: machine.clock.now()) else { return nil }
        return record
    }

    var entry: LoginSyncEntry? { record?.logins.first }

    func standing(_ snapshot: Snapshot) -> LoginSyncStanding? {
        snapshot.accounts.first { $0.home == home }?.loginSync
    }

    func settings(_ snapshot: Snapshot) -> SettingsModel {
        SettingsModel(snapshot: snapshot, settings: SettingsStore(environment: machine.environment).load(), launchAtLogin: false,
                      version: "", homeDirectory: machine.home, now: machine.clock.now())
    }

    /// "Sync" or "Stop Syncing" as the block of `snapshot` offers it, for the
    /// logins it names (`SettingsLoginSync.targets`).
    func pressButton(_ snapshot: Snapshot, expecting button: SettingsLoginSync.SyncButton) throws {
        let block = settings(snapshot).general.loginSync
        #expect(block.button == button)
        _ = try LoginSyncConsent(environment: machine.environment).press(button.turnsOn, identities: block.targets, settings: SettingsStore(environment: machine.environment))
    }

    /// The consent of `SyncMac.identity` in this Mac's file, as JSON.
    var rawConsent: [String: Any]? {
        (rawFile?["syncConsents"] as? [String: [String: Any]])?[Self.identity]
    }

    /// This Mac's file as JSON, to see which keys it holds at all.
    var rawFile: [String: Any]? {
        machine.cloud.file(atPath: syncFile).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The fields of a login entry written while Sync is off (ADR 0006).
    static let fingerprintFields = ["accessExpiresAt", "head", "identity", "lineage", "receives"]

    /// `other`'s file, from an app that knows token keys, holding `head`,
    /// its consent tagged as a Mac holding `tokens` tags it.
    func putHolder(_ other: SyncMac, head: String, lineage: [String] = [], writtenAt: Date? = nil, consent: LoginSyncConsentMark? = nil, tokens: [String] = []) throws {
        try put(LoginSyncRecord(
            macID: other.macID, macName: "노트북", writtenAt: writtenAt ?? machine.clock.now(), loginChain: LoginSyncRecord.chain,
            consents: consent.map { [Self.identity: $0] } ?? [:],
            logins: [LoginSyncEntry(identity: Self.identity, receives: true, head: head, lineage: lineage, accessExpiresAt: nil)]
        ).tagged(with: tokens))
    }
}

func sha(_ text: String) -> String { LoginCopies.fingerprint(text) }

extension LoginSyncRecord {
    /// This file's consent of each login's Login Identity tagged in that login
    /// with the key of each of `tokens`, as a Mac that held those tokens tags it.
    func tagged(with tokens: [String]) -> LoginSyncRecord {
        var record = self
        for index in record.logins.indices {
            let identity = record.logins[index].identity
            let keys = Dictionary(uniqueKeysWithValues: tokens.map { (sha($0), LoginTokenKey(refreshToken: $0, identity: identity)) })
            record.logins[index].consentTags = LoginSyncConsentTag.tags(consents[identity], identity: identity, keys: keys)
        }
        return record
    }

    /// A file whose every login's Login Identity has `consent`, "pressed" when
    /// `pressed` and on: the one-login files most tests need.
    init(macID: String, macName: String, writtenAt: Date, loginChain: Int?, consent: LoginSyncConsentMark?, pressed: Bool = false, logins: [LoginSyncEntry]) {
        self.init(macID: macID, macName: macName, writtenAt: writtenAt, loginChain: loginChain, logins: logins)
        self.consent = consent
        self.pressed = pressed && consent?.on == true ? Set(logins.map(\.identity)) : []
    }

    /// The consent of the first login's Login Identity; set, of every login's.
    var consent: LoginSyncConsentMark? {
        get { logins.first.flatMap { consents[$0.identity] } }
        set {
            consents = newValue.map { mark in Dictionary(logins.map { ($0.identity, mark) }, uniquingKeysWith: { first, _ in first }) } ?? [:]
            pressed = pressed.filter { consents[$0]?.on == true }
        }
    }
}

extension LoginSyncState {
    /// The consent of `SyncMac.identity`'s login.
    var consent: LoginSyncConsentMark? { consents[SyncMac.identity] }
}

/// A file as an app before token keys (0.7.0 to 0.9.x) writes it: a key check
/// when a key was put in, a login sealed with that key, no `loginChain`.
func olderAppFile(macID: String, name: String, writtenAt: Double, head: String, lineage: [String] = [], keyCheck: String? = "0123456789abcdef", sealed: String? = nil) -> String {
    let check = keyCheck.map { #","keyCheck":"\#($0)""# } ?? ""
    let seal = sealed.map { #","sealed":"\#($0)""# } ?? ""
    let line = lineage.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"format":1,"macID":"\#(macID)","macName":"\#(name)","writtenAt":\#(Int(writtenAt))\#(check),"logins":[{"identity":"\#(SyncMac.identity)","receives":true,"head":"\#(head)","lineage":[\#(line)]\#(seal)}]}"#
}

/// Login Sync (ADR 0006, ADR 0011): a Codex login kept in step between Macs
/// through iCloud Drive, so a renewal on one Mac never leaves the other holding
/// a spent token. "Sync" pressed on one Mac turns it on for every Mac holding
/// the login; the source is the lowest mac id, here `source`.
@Suite(.serialized) struct LoginSyncTests {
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

    /// "Sync" pressed on `pressedOn` alone; the other only has "iCloud Sync" on.
    func syncedCopies(daysLeft: Double, pressedOn: SyncMac? = nil) throws {
        source.login(refresh: "r1", daysLeft: daysLeft)
        receiver.login(refresh: "r1", daysLeft: daysLeft)
        try source.iCloudSync()
        try receiver.iCloudSync()
        try (pressedOn ?? source).pressSync()
    }

    // MARK: Renewal and taking

    @Test func theSourceRenewsAFiveDayLoginAndTheReceiverTakesIt() async throws {
        try syncedCopies(daysLeft: 4.5)
        source.answerRefresh("r2")
        let before = receiver.storedAuth

        await rounds(20) { receiver.storedRefresh == "r2" }

        #expect(source.tokenRequests == 1)
        #expect(receiver.tokenRequests == 0)
        #expect(receiver.storedRefresh == "r2")
        // Nothing was pressed on the receiver: it follows the consent in the source's file.
        #expect(SettingsStore(environment: receiver.machine.environment).load().codexLoginSync == false)
        #expect(receiver.entry?.receives == true)
        #expect(source.entry?.receives == false)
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

    /// The role comes from mac id order, not from where "Sync" was pressed.
    @Test func theLowestMacIDIsTheSourceWhereverSyncWasPressed() async throws {
        try syncedCopies(daysLeft: 4.5, pressedOn: receiver)
        source.answerRefresh("r2")
        receiver.answerRefresh("r2b")

        await rounds(20) { receiver.storedRefresh == "r2" }

        #expect(source.tokenRequests == 1)
        #expect(receiver.tokenRequests == 0)
        #expect(receiver.storedRefresh == "r2")
    }

    @Test func theSealedLoginLeavesICloudOnceTheReceiverHasIt() async throws {
        try syncedCopies(daysLeft: 4.5)
        source.answerRefresh("r2")
        var sealedSeen = false

        await rounds(20) {
            if source.entry?.sealed.isEmpty == false { sealedSeen = true }
            return receiver.storedRefresh == "r2"
        }
        await rounds(2)

        #expect(sealedSeen)
        for mac in [source, receiver] {
            let entry = try #require(mac.entry)
            #expect(entry.head == sha("r2"))
            #expect(entry.sealed.isEmpty)
        }
        #expect(receiver.standing(await receiver.round()) == .shared(macs: ["책상 Mac"], behind: 0))
    }

    /// The receiver was off while the source renewed: the first round after it
    /// starts reads the other Macs' files before its credential step, so it
    /// takes the login before anything could present the spent one.
    @Test func aMacThatWasOffTakesTheLoginInItsFirstRound() async throws {
        try syncedCopies(daysLeft: 4.5)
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

    /// The receiver stays off through two renewals: the source still holds the
    /// key of r1, so it seals r3 for it, and the receiver takes r3 at once.
    @Test func aMacBehindTwoRenewalsTakesTheLatest() async throws {
        try syncedCopies(daysLeft: 4.5)
        await receiver.round()
        receiver.send(to: source)
        source.answerRefresh("r2")
        for _ in 0..<14 {
            source.advance(minutes: 5)
            await source.round()
        }
        #expect(source.storedRefresh == "r2")
        source.answerRefresh("r3")
        source.advance(minutes: 5.2 * 24 * 60)
        for _ in 0..<14 {
            source.advance(minutes: 5)
            await source.round()
        }
        #expect(source.storedRefresh == "r3")
        #expect(source.entry?.sealed.map(\.from) == [sha("r1")])
        source.send(to: receiver)
        let wakeUp = UsageEngine(environment: receiver.machine.environment)
        receiver.advance(minutes: 5.3 * 24 * 60)

        await wakeUp.refresh()

        #expect(receiver.storedRefresh == "r3")
        #expect(receiver.tokenRequests == 0)
    }

    @Test func aSharedLoginIsNotRenewedEarlyInTheFirstHourOfARun() async throws {
        try syncedCopies(daysLeft: 4.5)
        source.answerRefresh("r2")

        await rounds(11)

        #expect(source.tokenRequests == 0)
    }

    @Test func aGapInTheRoundsStartsTheQuietHourAgain() async throws {
        try syncedCopies(daysLeft: 4.5)
        source.answerRefresh("r2")
        await rounds(10)
        // Asleep for 20 minutes: what the other Mac did meanwhile is not known.
        source.advance(minutes: 20)
        receiver.advance(minutes: 20)

        await rounds(5)

        #expect(source.tokenRequests == 0)
    }

    @Test func theReceiverDoesNotRenewWhileTheSourceHasDaysToDoIt() async throws {
        try syncedCopies(daysLeft: 2.5)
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
        try syncedCopies(daysLeft: 1.9)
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
        try syncedCopies(daysLeft: 1.9)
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

    /// The other Mac runs an app from before token keys: it could not take a
    /// login renewed here, so the source waits for Codex's own five minutes,
    /// and settings names that Mac to update.
    @Test(arguments: [true, false])
    func theSourceDoesNotRenewEarlyForAMacWithAnOlderApp(withKey: Bool) async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        try source.pressSync()
        source.answerRefresh("r2")

        var snapshot = Snapshot()
        for _ in 0..<20 {
            source.advance(minutes: 5)
            source.putRaw(olderAppFile(macID: receiver.macID, name: "노트북", writtenAt: source.now, head: sha("r1"), keyCheck: withKey ? "0123456789abcdef" : nil),
                          macID: receiver.macID)
            snapshot = await source.round()
        }

        #expect(source.tokenRequests == 0)
        #expect(source.standing(snapshot) == .shared(macs: ["노트북"], behind: 0))
        let block = source.settings(snapshot).general.loginSync
        #expect(block.stage == .on)
        #expect(block.lines.map(\.text) == ["동기화하고 있어요.", "노트북의 앱을 업데이트해 주세요. 그때까지 로그인을 미리 갱신하지 않아요."])
    }

    /// Two Macs receive, and the source is off past their two days: one of
    /// them renews, and the other takes its login instead of renewing too.
    @Test func ofTwoReceivingMacsOneRenews() async throws {
        let other = SyncMac(uuid: "CCCCCCCC-0000-0000-0000-000000000003", name: "작은 Mac")
        let receiving = [receiver, other]
        source.login(refresh: "r1", daysLeft: 1.9)
        for mac in receiving { mac.login(refresh: "r1", daysLeft: 1.9) }
        try source.pressSync()
        for mac in receiving { try mac.iCloudSync() }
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

    enum Unread: CaseIterable { case none, notDownloaded, newerFormat, unreadable, brokenFor29Days, brokenFor31Days }

    /// A file in the folder this Mac has never read (not downloaded, from a
    /// newer app, broken) may be a Mac ranking itself the source of this
    /// login: nothing is renewed early while it is there, until it has not
    /// changed for a month.
    @Test(arguments: Unread.allCases)
    func aFileNeverReadStopsEarlyRenewal(_ unread: Unread) async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        try source.pressSync()
        source.answerRefresh("r2")
        let cloud = source.machine.cloud
        let path = LoginSyncKeeper.folder(cloud) + "/0000000000000001.json"
        let now = source.machine.clock.now()
        switch unread {
        case .none: break
        case .notDownloaded: cloud.put(Data("{}".utf8), atPath: path, isDataless: true)
        case .newerFormat: cloud.put(Data(#"{"format":2}"#.utf8), atPath: path)
        case .unreadable: cloud.put(Data("{".utf8), atPath: path)
        case .brokenFor29Days: cloud.put(Data("{".utf8), atPath: path, modifiedAt: now.addingTimeInterval(-29 * 86_400))
        case .brokenFor31Days: cloud.put(Data("{".utf8), atPath: path, modifiedAt: now.addingTimeInterval(-31 * 86_400))
        }

        for _ in 0..<20 {
            source.advance(minutes: 5)
            try source.putHolder(receiver, head: sha("r1"))
            await source.round()
        }

        #expect(source.tokenRequests == ([.none, .brokenFor31Days].contains(unread) ? 1 : 0))
    }

    // MARK: A spent token is never sent

    /// The other Mac renewed and its file says so, but sealed nothing for this
    /// Mac: the token here is spent, so nothing is sent, even with the access
    /// token about to expire.
    @Test func aMacBehindNeverSendsItsSpentToken() async throws {
        receiver.login(refresh: "r1", daysLeft: 10 / 1440)
        try receiver.pressSync()
        receiver.answerRefresh("r2")
        try receiver.put(LoginSyncRecord(
            macID: source.macID, macName: "책상 Mac", writtenAt: receiver.machine.clock.now(), loginChain: LoginSyncRecord.chain,
            consent: LoginSyncConsentMark(on: true, at: receiver.machine.clock.now()),
            logins: [LoginSyncEntry(identity: SyncMac.identity, receives: false, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: nil)]
        ))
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
        try source.pressSync()
        try receiver.iCloudSync()

        await rounds(2)

        #expect(receiver.standing(await receiver.round()) == .alone)
    }

    // MARK: A rewound login

    /// The receiver's `auth.json` is put back to r1 after it took r2 (a backup):
    /// the source never takes the old login, and the receiver, behind again,
    /// takes r2 back with the key of r1 the source still holds.
    @Test func aRewoundMacTakesTheLatestAndIsNeverTakenFrom() async throws {
        try syncedCopies(daysLeft: 4.5)
        source.answerRefresh("r2")
        await rounds(20) { receiver.storedRefresh == "r2" }
        #expect(receiver.storedRefresh == "r2")
        await rounds(2)

        receiver.login(refresh: "r1", daysLeft: 0.5)
        receiver.answerRefresh("never")
        await receiver.round()
        #expect(receiver.entry?.head == sha("r1"))
        #expect(receiver.entry?.lineage == [])
        receiver.send(to: source)
        await rounds(3) { receiver.storedRefresh == "r2" }

        #expect(source.storedRefresh == "r2")
        #expect(source.tokenRequests == 1)
        #expect(receiver.storedRefresh == "r2")
        #expect(receiver.tokenRequests == 0)
    }

    /// The receiver is put back to r1 after it had gone on to r3, while the
    /// source is still at r2 and seals it for r1: r2 is a token the receiver
    /// already spent, never taken.
    @Test func aRewoundMacNeverTakesALoginItMovedPast() async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.pressSync()
        await source.round()
        source.login(refresh: "r2", daysLeft: 8)
        let lineage = LoginLineage(environment: receiver.machine.environment)
        for token in ["r1", "r2", "r3"] { _ = lineage.observe(home: receiver.home, identity: SyncMac.identity, head: sha(token)) }
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.iCloudSync()
        receiver.answerRefresh("never")

        await rounds(4)
        let snapshot = await receiver.round()

        #expect(source.entry?.sealed.map(\.from) == [sha("r1")])
        #expect(receiver.storedRefresh == "r1")
        #expect(receiver.standing(snapshot) == .rewound)
        #expect(receiver.tokenRequests == 0)
    }

    /// Codex renews the login after the round read `auth.json` and before a
    /// login sealed for the old token is taken: what Codex wrote stays, and
    /// the round goes on with it.
    @Test func aLoginCodexWritesWhileOneIsTakenStays() async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.pressSync()
        await source.round()
        source.login(refresh: "r2", daysLeft: 10)
        try source.putHolder(receiver, head: sha("r1"))
        source.advance(minutes: 5)
        await source.round()
        let sealed = try #require(source.record)
        #expect(sealed.logins.first?.sealed.map(\.from) == [sha("r1")])
        receiver.login(refresh: "r1", daysLeft: 8)
        let read = try #require(CodexAuth.read(home: receiver.home, files: receiver.machine.files))

        receiver.login(refresh: "r-codex", daysLeft: 10)
        var account = AccountSnapshot(provider: .codex, home: receiver.home, name: "codex", isDefault: true)
        account.loginIdentity = SyncMac.identity
        let round = LoginSyncRound(consents: sealed.consents, macID: receiver.macID, others: [sealed], fresh: true, settled: true)
        let prepared = round.prepare(account, auth: read, mayWrite: true, environment: receiver.machine.environment)

        #expect(receiver.storedRefresh == "r-codex")
        #expect(prepared.auth.refreshToken == "r-codex")
    }

    /// A file claiming to be ahead with a login this Mac already moved past
    /// (an older app's rewound copy, or a made-up file) is never taken, even
    /// sealed with the right key.
    @Test func aLoginThisMacMovedPastIsNeverTaken() async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.pressSync()
        await source.round()
        source.login(refresh: "r2", daysLeft: 8)
        await source.round()
        let identity = SyncMac.identity
        let old = SealedLogin(tokens: ["access_token": Codex.jwt(exp: source.now + 10 * 86_400, tag: "r1"), "refresh_token": "r1", "id_token": SyncMac.idToken()])!
        try source.put(LoginSyncRecord(
            macID: receiver.macID, macName: "노트북", writtenAt: source.machine.clock.now(), loginChain: LoginSyncRecord.chain,
            consent: LoginSyncConsentMark(on: true, at: source.machine.clock.now()),
            logins: [LoginSyncEntry(identity: identity, receives: true, head: sha("r1"), lineage: [sha("r2")], accessExpiresAt: nil,
                                    sealed: [SealedFor(from: sha("r2"), login: try LoginSeal.seal(old, key: LoginTokenKey(refreshToken: "r2", identity: identity),
                                                                                               macID: receiver.macID, identity: identity, to: sha("r1"), from: sha("r2")))])]
        ))

        source.advance(minutes: 5)
        await source.round()
        source.advance(minutes: 5)
        await source.round()

        #expect(source.storedRefresh == "r2")
    }

    /// A Mac holding this login in two Codex homes, the first in its file
    /// another login of the same account: the login is sealed for the one behind.
    @Test(arguments: ["x1", "r2"])
    func aLoginIsSealedForAMacBehindWhateverElseItsFileHolds(firstHead: String) async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.pressSync()
        await source.round()
        source.login(refresh: "r2", daysLeft: 8)
        try source.put(LoginSyncRecord(
            macID: receiver.macID, macName: "노트북", writtenAt: source.machine.clock.now(), loginChain: LoginSyncRecord.chain,
            logins: [LoginSyncEntry(identity: SyncMac.identity, receives: true, head: sha(firstHead), lineage: firstHead == "r2" ? [sha("r1")] : [], accessExpiresAt: nil),
                     LoginSyncEntry(identity: SyncMac.identity, receives: true, head: sha("r1"), lineage: [], accessExpiresAt: nil)]
        ))

        source.advance(minutes: 5)
        await source.round()

        #expect(source.entry?.sealed.map(\.from) == [sha("r1")])
    }

    /// Behind another Mac, the login here is spent: it is not sealed for a Mac
    /// further behind, which takes it from the Mac ahead instead.
    @Test func aMacBehindSealsNothingForAMacFurtherBehind() async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.pressSync()
        await source.round()
        source.login(refresh: "r2", daysLeft: 8)
        try source.putHolder(receiver, head: sha("r1"))
        let third = SyncMac(uuid: "CCCCCCCC-0000-0000-0000-000000000003", name: "작은 Mac")
        try source.put(LoginSyncRecord(
            macID: third.macID, macName: "작은 Mac", writtenAt: source.machine.clock.now(), loginChain: LoginSyncRecord.chain,
            logins: [LoginSyncEntry(identity: SyncMac.identity, receives: true, head: sha("r3"), lineage: [sha("r1"), sha("r2")], accessExpiresAt: nil)]
        ))

        source.advance(minutes: 5)
        await source.round()
        source.advance(minutes: 5)
        let snapshot = await source.round()

        #expect(source.standing(snapshot) == .behind(macID: third.macID, macName: "작은 Mac"))
        #expect(source.entry?.sealed == [])
    }

    /// Rewound with no Mac ahead to take from, a login is never renewed.
    @Test func aRewoundLoginAloneIsNeverRenewed() async throws {
        source.login(refresh: "r1", daysLeft: 3 / 1440)
        try source.pressSync()
        let lineage = LoginLineage(environment: source.machine.environment)
        _ = lineage.observe(home: source.home, identity: SyncMac.identity, head: sha("r1"))
        _ = lineage.observe(home: source.home, identity: SyncMac.identity, head: sha("r2"))
        source.answerRefresh("r3")

        let snapshot = await source.round()

        #expect(source.tokenRequests == 0)
        #expect(source.standing(snapshot) == .rewound)
    }

    // MARK: Codex renewed on its own

    /// The app no longer holds r1 once Codex renewed it; the key of r1 kept in
    /// the state folder seals the new login for the Mac still at r1. Without
    /// it the receiver stays behind, takes nothing, and is named.
    @Test(arguments: [true, false])
    func codexRenewingOnItsOwnHandsTheLoginOverWithTheKeptKey(keyKept: Bool) async throws {
        try syncedCopies(daysLeft: 8)
        await rounds(2)
        #expect(source.hasRing)
        if !keyKept { try FileManager.default.removeItem(atPath: source.ringPath) }
        source.login(refresh: "r2", daysLeft: 10)

        await rounds(3) { receiver.storedRefresh == "r2" }
        let snapshot = await receiver.round()
        let sourceSnapshot = await source.round()

        #expect(receiver.storedRefresh == (keyKept ? "r2" : "r1"))
        #expect(source.tokenRequests == 0)
        #expect(receiver.tokenRequests == 0)
        if !keyKept {
            #expect(source.entry?.sealed == [])
            #expect(receiver.standing(snapshot) == .behind(macID: source.macID, macName: "책상 Mac"))
            #expect(sourceSnapshot.loginSync?.logins[source.home]?.cannotReach == ["노트북"])
        }
    }

    /// With two Codex logins on both Macs, a Mac out of reach on one is named
    /// for that one alone: copying the other's auth.json there would replace
    /// that Mac's login with a different one.
    @Test func aMacOutOfReachIsNamedOnlyForTheLoginItIsBehindOn() async throws {
        try syncedCopies(daysLeft: 8)
        let work = source.machine.path(".codex-work")
        for mac in [source, receiver] { mac.login(refresh: "w1", daysLeft: 8, user: "user-2", folder: ".codex-work") }
        await rounds(2)
        // The work login came after "Sync": the block offers it again, for both.
        try source.pressButton(await source.round(), expecting: .sync)
        await rounds(2)
        try FileManager.default.removeItem(atPath: source.ringPath)
        source.login(refresh: "r2", daysLeft: 10)

        await rounds(3)
        let snapshot = await source.round()

        #expect(snapshot.loginSync?.logins[source.home]?.cannotReach == ["노트북"])
        #expect(snapshot.loginSync?.logins[work]?.cannotReach == [])
        #expect(snapshot.loginSync?.logins[work]?.peers == [LoginSyncPeer(name: "노트북")])
        let settings = source.settings(snapshot)
        #expect(settings.account(source.home)?.loginSync?.status == "노트북에는 로그인을 넘겨줄 수 없어요. 이 Mac의 auth.json을 그 Mac에 다시 복사해 주세요.")
        #expect(settings.account(work)?.loginSync?.status == "다른 Mac 1대와 동기화하고 있어요.")
        #expect(settings.general.loginSync.lines.map(\.text).filter { $0.contains("auth.json") }
            == ["노트북에는 codex 계정의 로그인을 넘겨줄 수 없어요. 이 Mac에 있는 codex 계정의 auth.json을 그 Mac에 다시 복사해 주세요."])
    }

    // MARK: What holds a sealed login

    enum Holder: CaseIterable { case live, goneAMonth, notListed, olderApp }

    /// A login is sealed only for a Mac whose file, less than 30 days old and
    /// from an app that knows token keys, holds a fingerprint of its lineage.
    @Test(arguments: Holder.allCases)
    func onlyALiveMacBehindIsSealedFor(_ holder: Holder) async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.pressSync()
        await source.round()
        source.login(refresh: "r2", daysLeft: 10)
        let now = source.machine.clock.now()
        switch holder {
        case .live: try source.putHolder(receiver, head: sha("r1"))
        case .goneAMonth: try source.putHolder(receiver, head: sha("r1"), writtenAt: now.addingTimeInterval(-31 * 86_400))
        case .notListed: try source.putHolder(receiver, head: sha("elsewhere"))
        case .olderApp: source.putRaw(olderAppFile(macID: receiver.macID, name: "노트북", writtenAt: now.timeIntervalSince1970, head: sha("r1")), macID: receiver.macID)
        }

        source.advance(minutes: 5)
        await source.round()

        let entry = try #require(source.entry)
        #expect(entry.head == sha("r2"))
        #expect(entry.sealed.map(\.from) == (holder == .live ? [sha("r1")] : []))
    }

    /// Only a file that reads and holds this head or one after it lets the
    /// sealed login go: one gone from the folder or not downloaded keeps it.
    @Test func aSealedLoginStaysUntilAFileShowsTheMacCaughtUp() async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.pressSync()
        await source.round()
        source.login(refresh: "r2", daysLeft: 10)
        try source.putHolder(receiver, head: sha("r1"))
        source.advance(minutes: 5)
        await source.round()
        #expect(source.entry?.sealed.isEmpty == false)
        let path = LoginSyncKeeper.folder(source.machine.cloud) + "/" + receiver.macID + ".json"

        try? source.machine.cloud.removeFile(atPath: path)
        source.advance(minutes: 5)
        await source.round()
        #expect(source.entry?.sealed.isEmpty == false)

        try source.putHolder(receiver, head: sha("r2"), lineage: [sha("r1")])
        source.advance(minutes: 5)
        await source.round()
        #expect(source.entry?.sealed == [])
    }

    /// A Mac behind whose file is dated a year ahead is sealed for a month
    /// from when this Mac first read that file, then no more while the same
    /// file stays, pass after pass.
    @Test func aFileDatedAheadIsSealedForAMonthFromItsFirstReadOnly() async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.pressSync()
        await source.round()
        source.login(refresh: "r2", daysLeft: 400)
        try source.putHolder(receiver, head: sha("r1"), writtenAt: source.machine.clock.now().addingTimeInterval(365 * 86_400))
        source.advance(minutes: 5)
        await source.round()
        #expect(source.entry?.sealed.map(\.from) == [sha("r1")])

        source.advance(minutes: 29 * 1440)
        await source.round()
        #expect(source.entry?.sealed.map(\.from) == [sha("r1")])

        for pass in 1...3 {
            source.advance(minutes: 1440 + 1)
            await source.round()
            #expect(source.entry?.sealed == [], "pass \(pass) after the month")
        }
    }

    // MARK: The consent

    /// Copies on two Macs with "iCloud Sync" alone: neither renews early or
    /// seals; Codex's five minutes stand.
    @Test func beforeSyncIsPressedNothingIsSealedTakenOrRenewedEarly() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.iCloudSync()
        try receiver.iCloudSync()
        source.answerRefresh("r2")
        receiver.answerRefresh("r2b")

        await rounds(20)
        let snapshot = await source.round()

        #expect(source.tokenRequests == 0)
        #expect(receiver.tokenRequests == 0)
        #expect(source.standing(snapshot) == .shared(macs: ["노트북"], behind: 0))
        for mac in [source, receiver] {
            let file = try #require(mac.rawFile)
            #expect(file.keys.sorted() == ["format", "loginChain", "logins", "macID", "macName", "writtenAt"])
            let logins = try #require(file["logins"] as? [[String: Any]])
            #expect(logins.map { $0.keys.sorted() } == [SyncMac.fingerprintFields])
        }

        source.advance(minutes: 4.5 * 1440 - 4)
        await source.round()
        #expect(source.tokenRequests == 1)
    }

    /// A login sealed for this Mac is taken only once a consent was seen: before
    /// that, nothing comes in either.
    @Test(arguments: [false, true])
    func aMacBehindTakesOnlyOnceSyncIsOn(syncOn: Bool) async throws {
        receiver.login(refresh: "r1", daysLeft: 3 / 1440)
        try receiver.iCloudSync()
        receiver.answerRefresh("r3")
        let identity = SyncMac.identity
        let renewed = SealedLogin(tokens: ["access_token": Codex.jwt(exp: receiver.now + 10 * 86_400, tag: "r2"), "refresh_token": "r2", "id_token": SyncMac.idToken()])!
        let r1 = LoginTokenKey(refreshToken: "r1", identity: identity)
        try receiver.put(LoginSyncRecord(
            macID: source.macID, macName: "책상 Mac", writtenAt: receiver.machine.clock.now(), loginChain: LoginSyncRecord.chain,
            consent: syncOn ? LoginSyncConsentMark(on: true, at: receiver.machine.clock.now()) : nil,
            logins: [LoginSyncEntry(identity: identity, receives: false, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: nil,
                                    sealed: [SealedFor(from: sha("r1"), login: try LoginSeal.seal(renewed, key: r1, macID: source.macID, identity: identity, to: sha("r2"), from: sha("r1")))])]
        ).tagged(with: ["r1", "r2"]))

        var snapshot = await receiver.round()
        receiver.advance(minutes: 1)
        snapshot = await receiver.round()

        #expect(receiver.tokenRequests == 0)
        #expect(receiver.storedRefresh == (syncOn ? "r2" : "r1"))
        if !syncOn { #expect(receiver.standing(snapshot) == .behind(macID: source.macID, macName: "책상 Mac")) }
    }

    /// The consent outlives the Mac it was pressed on: with that Mac's file
    /// gone, the receiver keeps syncing and shows the block, and "Stop Syncing"
    /// there reaches the Mac it was pressed on.
    @Test func theConsentOutlivesThePressedMacAndStopsFromAnyMac() async throws {
        try syncedCopies(daysLeft: 8)
        await rounds(2)
        #expect(receiver.consent == .mark(LoginSyncConsentMark(on: true, at: try #require(source.record?.consent?.at))))
        try? receiver.machine.cloud.removeFile(atPath: LoginSyncKeeper.folder(receiver.machine.cloud) + "/" + source.macID + ".json")

        receiver.advance(minutes: 5)
        var snapshot = await receiver.round()
        #expect(snapshot.loginSync?.consent?.on == true)
        #expect(receiver.settings(snapshot).general.loginSync.stage == .on)

        receiver.advance(minutes: 1)
        snapshot = try await receiver.stopSync()
        #expect(snapshot.loginSync?.consent?.on == false)
        receiver.send(to: source)
        source.advance(minutes: 5)
        snapshot = await source.round()
        #expect(snapshot.loginSync?.consent?.on == false)
        #expect(source.settings(snapshot).general.loginSync.stage == .offer)
    }

    /// "Stop Syncing" pressed while a pass takes up an older "Sync" from
    /// another Mac's file stays pressed: the pass never writes the consent it
    /// read before the press over it.
    @Test func stopSyncingPressedDuringAPassIsNotUndoneByAnOlderConsent() async throws {
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.pressSync()
        receiver.advance(minutes: 1)
        let remote = LoginSyncConsentMark(on: true, at: receiver.machine.clock.now())
        try receiver.putHolder(source, head: sha("r1"), consent: remote, tokens: ["r1"])
        receiver.advance(minutes: 1)
        let pressedAt = receiver.machine.clock.now()
        #expect(remote.at < pressedAt)

        let environment = receiver.machine.environment
        let consentPath = LoginSyncConsent(environment: environment).path
        let hooked = Box<Bool>()
        let stopped = Box<Bool>()
        let landed = DispatchSemaphore(value: 0)
        // The press comes as the pass is about to keep the consent it read,
        // older than the press. It may have to wait for the pass; the pass
        // waits a while for it, then goes on.
        receiver.machine.files.beforeWrite { path in
            guard path == consentPath, hooked.value == nil else { return }
            hooked.set(true)
            Thread.detachNewThread {
                _ = try? LoginSyncConsent(environment: environment).press(false, identities: [SyncMac.identity], settings: SettingsStore(environment: environment))
                stopped.set(true)
                landed.signal()
            }
            _ = landed.wait(timeout: .now() + 1)
        }

        await receiver.round()
        for _ in 0..<5000 where stopped.value == nil { try await Task.sleep(nanoseconds: 1_000_000) }

        #expect(hooked.value == true)
        #expect(receiver.consent == .mark(LoginSyncConsentMark(on: false, at: pressedAt)))
        receiver.advance(minutes: 5)
        let snapshot = await receiver.round()
        #expect(snapshot.loginSync?.consent == LoginSyncConsentMark(on: false, at: pressedAt))
    }

    /// A consent dated far ahead of this Mac's clock, as only a forged file or
    /// a clock off by more than the renewal check lets in would date it, is
    /// neither taken nor written on.
    @Test func aConsentDatedFarAheadIsNotTaken() async throws {
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.iCloudSync()
        try receiver.putHolder(source, head: sha("r1"), consent: LoginSyncConsentMark(on: true, at: receiver.machine.clock.now().addingTimeInterval(365 * 86_400)), tokens: ["r1"])

        let snapshot = await receiver.round()

        #expect(snapshot.loginSync?.consent == nil)
        #expect(receiver.consent == .none)
        #expect(receiver.record?.consent == nil)
    }

    /// One kept here before is dropped at the next pass, and does not come
    /// back once the clock reaches it.
    @Test func aConsentKeptFromFarAheadIsDropped() async throws {
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.iCloudSync()
        let ahead = receiver.machine.clock.now().addingTimeInterval(30 * 86_400)
        receiver.machine.writeJSON(["logins": [SyncMac.identity: ["on": true, "at": ahead.timeIntervalSince1970]]], to: LoginSyncConsent(environment: receiver.machine.environment).path)
        #expect(receiver.consent == .mark(LoginSyncConsentMark(on: true, at: ahead)))

        var snapshot = await receiver.round()
        #expect(snapshot.loginSync?.consent == nil)
        #expect(receiver.consent == .none)

        receiver.advance(minutes: 31 * 1440)
        snapshot = await receiver.round()
        #expect(snapshot.loginSync?.consent == nil)
    }

    /// "Stop Syncing" on a Mac whose clock is an hour behind the Mac that
    /// turned Sync on still turns it off.
    @Test func stopSyncingWinsOnAMacWhoseClockIsBehind() async throws {
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.iCloudSync()
        let remote = LoginSyncConsentMark(on: true, at: receiver.machine.clock.now().addingTimeInterval(60 * 60))
        try receiver.putHolder(source, head: sha("r1"), consent: remote, tokens: ["r1"])
        #expect(await receiver.round().loginSync?.consent == remote)

        receiver.advance(minutes: 1)
        let snapshot = try await receiver.stopSync()

        #expect(snapshot.loginSync?.consent?.on == false)
        #expect(try #require(receiver.record?.consent).at > remote.at)
    }

    /// The block stays on the Mac where Sync was pressed while it is heard
    /// from, and moves to the others once its file is 30 days old.
    @Test(arguments: [29.0, 31.0])
    func theBlockMovesOnceThePressedMacIsGoneAMonth(days: Double) async throws {
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.iCloudSync()
        let at = receiver.machine.clock.now()
        try receiver.put(LoginSyncRecord(
            macID: source.macID, macName: "책상 Mac", writtenAt: at, loginChain: LoginSyncRecord.chain,
            consent: LoginSyncConsentMark(on: true, at: at), pressed: true,
            logins: [LoginSyncEntry(identity: SyncMac.identity, receives: false, head: sha("r1"), lineage: [], accessExpiresAt: nil)]
        ).tagged(with: ["r1"]))
        #expect(!receiver.settings(await receiver.round()).general.loginSync.isShown)
        receiver.advance(minutes: days * 1440)

        let snapshot = await receiver.round()

        #expect(snapshot.loginSync?.consent?.on == true)
        #expect(receiver.settings(snapshot).general.loginSync.isShown == (days > 30))
    }

    /// "Stop Syncing" keeps the login sealed for a Mac already behind until it
    /// has it, and it is still taken there; nothing is sealed after that.
    @Test func stopSyncingFinishesHandingOverThenStops() async throws {
        try syncedCopies(daysLeft: 8)
        await rounds(2)
        source.login(refresh: "r2", daysLeft: 10)
        await source.round()
        #expect(source.entry?.sealed.isEmpty == false)

        source.advance(minutes: 1)
        try await source.stopSync()
        #expect(source.rawConsent?["on"] as? Bool == false)
        #expect(source.entry?.sealed.isEmpty == false)

        await rounds(3) { receiver.storedRefresh == "r2" }
        #expect(receiver.storedRefresh == "r2")
        await rounds(2)
        #expect(source.entry?.sealed == [])

        source.login(refresh: "r3", daysLeft: 10)
        await rounds(2)
        #expect(source.entry?.sealed == [])
        #expect(receiver.storedRefresh == "r2")
    }

    @Test func turningICloudSyncOffDeletesThisMacsFileAndKeys() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        try source.pressSync()
        await source.round()
        #expect(source.record != nil)
        #expect(source.hasRing)

        _ = try SettingsStore(environment: source.machine.environment).update { $0.macTotals = false }
        _ = await source.engine.settingsChanged()
        let snapshot = await source.engine.waitForLoginSync()

        #expect(source.machine.cloud.file(atPath: source.syncFile) == nil)
        #expect(!source.hasRing)
        #expect(snapshot.loginSync == nil)
    }

    @Test func withoutMacTotalsNothingTouchesTheLoginSyncFolder() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        try source.pressSync()
        _ = try SettingsStore(environment: source.machine.environment).update { $0.macTotals = false }

        let snapshot = await source.round()

        #expect(!source.machine.cloud.calls.contains { $0.contains(LoginSyncKeeper.folderName) })
        #expect(snapshot.loginSync == nil)
    }

    /// Where a key was put in before ADR 0011, the consent stands with nothing
    /// pressed again, and the old key file goes.
    @Test func aMacThatHadAKeyKeepsSyncingAndLosesTheKeyFile() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        _ = try SettingsStore(environment: source.machine.environment).update {
            $0.macTotals = true
            $0.codexLoginSync = true
        }
        let old = LegacyLoginSyncKey(environment: source.machine.environment).path
        try FileManager.default.createDirectory(atPath: source.machine.state, withIntermediateDirectories: true)
        try Data("AUB1-x\n".utf8).write(to: URL(fileURLWithPath: old))

        let snapshot = await source.round()

        #expect(!FileManager.default.fileExists(atPath: old))
        #expect(snapshot.loginSync?.consent?.on == true)
        #expect(source.record?.pressed == [SyncMac.identity])
    }

    /// Seen once on another Mac, a login is never signed out from here, even
    /// when no file shows that Mac any more.
    @Test func aLoginOnceSeenElsewhereIsRemovedWithoutSigningOut() async throws {
        try syncedCopies(daysLeft: 8)
        await rounds(2)
        var account = try #require((await source.round()).accounts.first { $0.home == source.home })
        account.loginSync = .alone

        let removal = AccountRemoval(environment: source.machine.environment)
        #expect(removal.treatsAsCopy(account))
        #expect(!removal.confirmation(for: account).signsOut)
        #expect(AccountRemoval(environment: FakeMachine().environment).treatsAsCopy(account) == false)
    }

    enum Unsure: CaseIterable { case writeFails, driveOffInANewRun }

    /// The receiver's last pass did not write its file, or a new run cannot
    /// reach iCloud Drive at all: where the login stands is not known well
    /// enough, and the receiver does not renew at the app's margin, where the
    /// source renews the same token.
    @Test(arguments: Unsure.allCases)
    func aReceiverWithoutAFreshPassDoesNotRenew(_ unsure: Unsure) async throws {
        try syncedCopies(daysLeft: 8)
        await rounds(2)
        #expect(receiver.entry?.receives == true)
        receiver.answerRefresh("r2")
        receiver.advance(minutes: 8 * 1440 - 10 - 8)
        var engine = receiver.engine
        switch unsure {
        case .writeFails:
            receiver.machine.cloud.failWrites()
        case .driveOffInANewRun:
            receiver.machine.cloud.turnOffDrive()
            engine = UsageEngine(environment: receiver.machine.environment)
        }

        var snapshot = await engine.refresh()
        for _ in 0..<3 {
            receiver.advance(minutes: 1)
            _ = await engine.refresh()
            snapshot = await engine.waitForLoginSync()
        }

        switch unsure {
        case .writeFails: #expect(snapshot.loginSync?.writeFailed == true)
        case .driveOffInANewRun: #expect(snapshot.loginSync?.status == .iCloudDriveOff)
        }
        #expect(receiver.tokenRequests == 0)
        #expect(receiver.storedRefresh == "r1")
    }

    /// "Stop Syncing" whose setting cannot be saved changes nothing: the
    /// consent file is put back as it was, and the passes still sync.
    @Test func aPressWhoseSettingIsNotSavedLeavesTheConsentAsItWas() async throws {
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.pressSync()
        await receiver.round()
        let kept = receiver.consent
        let store = SettingsStore(environment: receiver.machine.environment)
        receiver.machine.files.refuseWrites(to: store.path)
        receiver.advance(minutes: 1)

        #expect(throws: (any Error).self) { try LoginSyncConsent(environment: receiver.machine.environment).press(false, identities: [SyncMac.identity], settings: store) }

        #expect(receiver.consent == kept)
        receiver.advance(minutes: 5)
        let snapshot = await receiver.round()
        #expect(snapshot.loginSync?.consent?.on == true)
        #expect(receiver.record?.consent?.on == true)
    }

    /// A press whose setting cannot be saved, and whose consent cannot be put
    /// back either, stands: it is returned, and the passes apply it.
    @Test func aPressWhoseConsentCannotBePutBackStandsAsReturned() async throws {
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.iCloudSync()
        let store = SettingsStore(environment: receiver.machine.environment)
        receiver.machine.files.refuseWrites(to: store.path)
        receiver.machine.files.refuseRemovals()

        let settings = try LoginSyncConsent(environment: receiver.machine.environment).press(true, identities: [SyncMac.identity], settings: store)

        #expect(settings.codexLoginSync == false)
        guard case .mark(let mark) = receiver.consent else {
            Issue.record("no consent kept: \(receiver.consent)")
            return
        }
        #expect(mark.on)
        let snapshot = await receiver.round()
        #expect(snapshot.loginSync?.consent?.on == true)
    }

    /// A file whose consent is dated far ahead counts neither as a consent nor
    /// as "Sync" pressed on its Mac, so it cannot hide "Stop Syncing" from the
    /// Macs following the consent.
    @Test func aFileWithAConsentFarAheadIsNotCountedAsPressed() async throws {
        receiver.login(refresh: "r1", daysLeft: 8)
        try receiver.iCloudSync()
        let now = receiver.machine.clock.now()
        try receiver.putHolder(source, head: sha("r1"), consent: LoginSyncConsentMark(on: true, at: now), tokens: ["r1"])
        try receiver.put(LoginSyncRecord(
            macID: "0000000000000003", macName: "작은 Mac", writtenAt: now, loginChain: LoginSyncRecord.chain,
            consent: LoginSyncConsentMark(on: true, at: now.addingTimeInterval(LoginSyncPlan.clockSkew + 60 * 60)), pressed: true,
            logins: [LoginSyncEntry(identity: SyncMac.identity, receives: true, head: sha("r1"), lineage: [], accessExpiresAt: nil)]
        ).tagged(with: ["r1"]))

        let snapshot = await receiver.round()

        #expect(snapshot.loginSync?.consent?.on == true)
        #expect(snapshot.loginSync?.pressedOn == [])
        #expect(receiver.settings(snapshot).general.loginSync.stage == .on)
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
