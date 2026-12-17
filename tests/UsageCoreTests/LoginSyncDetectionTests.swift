import Foundation
import Testing
@testable import UsageCore

/// Login Sync with "iCloud Sync" on and no key this Mac may use (ADR 0006): the
/// fingerprints still go to iCloud Drive, so a copy of a login on another Mac is
/// seen, while nothing is sealed, taken or renewed early.
@Suite(.serialized) struct LoginSyncDetectionTests {
    let key = LoginSyncKey.generate()
    let source = SyncMac(uuid: "AAAAAAAA-0000-0000-0000-000000000001", name: "책상 Mac")
    let receiver = SyncMac(uuid: "BBBBBBBB-0000-0000-0000-000000000002", name: "노트북")
    let identity = LoginIdentity.codex(idToken: SyncMac.idToken())!

    func rounds(_ count: Int) async {
        for _ in 0..<count {
            source.advance(minutes: 5)
            receiver.advance(minutes: 5)
            await source.round()
            await receiver.round()
            source.send(to: receiver)
            receiver.send(to: source)
        }
    }

    func account(_ mac: SyncMac, _ snapshot: Snapshot) throws -> AccountSnapshot {
        try #require(snapshot.accounts.first { $0.home == mac.home })
    }

    func settingsRow(_ mac: SyncMac, _ snapshot: Snapshot) -> SettingsAccountRow? {
        SettingsModel(snapshot: snapshot, settings: SettingsStore(environment: mac.machine.environment).load(), launchAtLogin: false,
                      version: "", homeDirectory: mac.machine.home, now: mac.machine.clock.now()).account(mac.home)
    }

    // MARK: The file

    /// A key file left from before is not used without the consent: the file
    /// has no key check and no sealed login, as one written with no key file
    /// at all. With it, the same Macs get both.
    @Test(arguments: [false, true])
    func theFileCarriesTheKeyOnlyWithSharingOn(sharing: Bool) async throws {
        try source.holdLoginAhead(of: receiver, key: key)
        if sharing { try source.turnOn(key: key) } else { try source.detectOnly(keyLeft: key) }

        await source.round()
        await source.round()

        let file = try #require(source.rawFile)
        let logins = try #require(file["logins"] as? [[String: Any]])
        #expect((file["keyCheck"] as? String) == (sharing ? key.check : nil))
        #expect(file.keys.contains("keyCheck") == sharing)
        #expect(logins.count == 1)
        #expect((logins.first?["sealed"] != nil) == sharing)
        if !sharing { #expect(logins.map { $0.keys.sorted() } == [SyncMac.fingerprintFields]) }
        #expect(logins.first?["head"] as? String == sha("r2"))
        #expect(logins.first?["lineage"] as? [String] == [sha("r1")])
        #expect(FileManager.default.fileExists(atPath: LoginLineage(environment: source.machine.environment).path))
    }

    @Test func aFileWithoutAKeyCheckReadsBack() throws {
        let record = LoginSyncRecord(
            macID: "0123456789abcdef", macName: "책상 Mac", writtenAt: Date(timeIntervalSince1970: 1_796_116_443), keyCheck: nil,
            logins: [LoginSyncEntry(identity: identity, receives: false, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: Date(timeIntervalSince1970: 1_796_200_000), sealed: nil)]
        )
        let data = try LoginSyncCoding.encode(record)

        #expect(LoginSyncCoding.decode(data) == .record(record))
        let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(file["format"] as? Int == 1)
        #expect(!file.keys.contains("keyCheck"))
    }

    @Test func aKeyCheckThatIsThereMustStillBeOne() {
        let text = #"{"format":1,"macID":"0123456789abcdef","macName":"m","writtenAt":1796116443,"keyCheck":"nothex","logins":[]}"#
        guard case .unreadable = LoginSyncCoding.decode(Data(text.utf8)) else {
            Issue.record("read a file whose key check is not 16 hex digits")
            return
        }
    }

    // MARK: Renewing and taking

    /// Behind, with no key to use, a Mac renews nothing, even minutes before
    /// expiry: its token is spent. A key file left from before takes nothing
    /// without the consent; with it, the same file is taken.
    @Test(arguments: [false, true])
    func aMacBehindWithoutAKeyNeverRenewsAndTakesOnlyWithSharingOn(sharing: Bool) async throws {
        receiver.login(refresh: "r1", daysLeft: 3 / 1440)
        if sharing { try receiver.turnOn(key: key) } else { try receiver.detectOnly(keyLeft: key) }
        receiver.answerRefresh("r3")
        let renewed = SealedLogin(tokens: ["access_token": Codex.jwt(exp: receiver.now + 10 * 86_400, tag: "r2"), "refresh_token": "r2", "id_token": SyncMac.idToken()])!
        let ahead = LoginSyncRecord(
            macID: source.macID, macName: "책상 Mac", writtenAt: receiver.machine.clock.now(), keyCheck: key.check,
            logins: [LoginSyncEntry(identity: identity, receives: false, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: nil,
                                    sealed: try LoginSeal.seal(renewed, key: key, macID: source.macID, identity: identity, head: sha("r2")))]
        )
        receiver.machine.cloud.put(try LoginSyncCoding.encode(ahead), atPath: LoginSyncKeeper.folder(receiver.machine.cloud) + "/" + source.macID + ".json")

        var snapshot = await receiver.round()
        receiver.advance(minutes: 1)
        snapshot = await receiver.round()

        #expect(receiver.tokenRequests == 0)
        #expect(receiver.storedRefresh == (sharing ? "r2" : "r1"))
        if !sharing { #expect(receiver.standing(snapshot) == .behind(macID: source.macID, macName: "책상 Mac")) }
    }

    /// Copies on two Macs without a key: neither renews days early, since
    /// neither could hand the new login to the other; Codex's five minutes stand.
    @Test func copiesWithoutAKeyAreSeenAndNotRenewedEarly() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.detectOnly()
        try receiver.detectOnly()
        source.answerRefresh("r2")
        receiver.answerRefresh("r2b")

        await rounds(20)
        let snapshot = await source.round()

        #expect(source.tokenRequests == 0)
        #expect(receiver.tokenRequests == 0)
        #expect(source.standing(snapshot) == .shared(macs: ["노트북"], behind: 0))

        source.advance(minutes: 4.5 * 1440 - 4)
        await source.round()
        #expect(source.tokenRequests == 1)
    }

    /// A Mac with the key sees a copy on a Mac that uses none: that Mac could
    /// not take a login renewed early, so this one waits for Codex's five minutes.
    @Test func aMacWithAKeyDoesNotRenewEarlyForACopyWithoutOne() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.turnOn(key: key)
        try receiver.detectOnly()
        source.answerRefresh("r2")

        await rounds(20)
        let snapshot = await source.round()

        #expect(source.tokenRequests == 0)
        #expect(source.standing(snapshot) == .shared(macs: ["노트북"], behind: 0))
        // A Mac with no key is named as one, not as one with another key.
        #expect(snapshot.loginSync?.otherKeys == [])
        #expect(snapshot.loginSync?.sameKey == 0)
        #expect(snapshot.loginSync?.peers == [LoginSyncPeer(name: "노트북", hasKey: false)])
        let block = SettingsModel(snapshot: snapshot, settings: SettingsStore(environment: source.machine.environment).load(), launchAtLogin: false,
                                  version: "", homeDirectory: source.machine.home, now: source.machine.clock.now()).general.loginSync
        #expect(block.stage == .inUse)
        #expect(block.lines.map(\.text) == [
            "아직 같은 키를 쓰는 다른 Mac이 없어요.",
            "노트북에 아직 키가 없어서 미리 갱신하지 않아요.",
        ])
    }

    // MARK: What a found copy changes

    @Test func aCopyFoundWithoutAKeyIsNeitherSignedOutNorLeftUnsaid() async throws {
        source.login(refresh: "r1", daysLeft: 4.5)
        receiver.login(refresh: "r1", daysLeft: 4.5)
        try source.detectOnly()
        try receiver.detectOnly()

        await rounds(2)
        let snapshot = await source.round()
        let account = try account(source, snapshot)

        #expect(account.isSharedWithOtherMacs)
        let removal = AccountRemoval(environment: source.machine.environment)
        #expect(removal.treatsAsCopy(account))
        #expect(!removal.confirmation(for: account).signsOut)
        let sync = try #require(settingsRow(source, snapshot)?.loginSync)
        #expect(!sync.offersReceives)
        #expect(sync.isWarning)
        #expect(sync.status == "노트북에도 이 로그인이 있어요. 설정에서 같은 키를 넣어 주세요.")
    }

    /// The same account signed in on each Mac on its own: the logins never met,
    /// so nothing is shared, nothing is held back and nothing is said.
    @Test func theSameAccountSignedInOnEachMacStandsAlone() async throws {
        _ = LoginLineage(environment: source.machine.environment).observe(home: source.home, identity: identity, head: sha("a0"))
        _ = LoginLineage(environment: receiver.machine.environment).observe(home: receiver.home, identity: identity, head: sha("b0"))
        source.login(refresh: "a1", daysLeft: 4.5)
        receiver.login(refresh: "b1", daysLeft: 4.5)
        try source.detectOnly()
        try receiver.detectOnly()

        await rounds(2)
        let snapshots = [await source.round(), await receiver.round()]

        for (mac, snapshot) in zip([source, receiver], snapshots) {
            let account = try account(mac, snapshot)
            #expect(account.loginSync == .alone)
            #expect(!account.isSharedWithOtherMacs)
            #expect(AccountRemoval(environment: mac.machine.environment).confirmation(for: account).signsOut)
            #expect(settingsRow(mac, snapshot)?.loginSync == nil)
        }
        #expect(receiver.record?.logins.first?.identity == source.record?.logins.first?.identity)
    }

    // MARK: Words

    static let seoul = TimeZone(identifier: "Asia/Seoul")!

    func row(_ standing: LoginSyncStanding, sharing: Bool, key: LoginSyncState.Key, expiresAt: Date? = nil) -> SettingsAccountLoginSync? {
        var account = AccountSnapshot(provider: .codex, home: "/h/.codex", name: "codex", isDefault: true)
        account.loginSync = standing
        account.accessExpiresAt = expiresAt
        let snapshot = Snapshot(accounts: [account], loginSync: LoginSyncState(status: .ready, key: key))
        return SettingsModel(snapshot: snapshot, settings: AppSettings(macTotals: true, codexLoginSync: sharing), launchAtLogin: false,
                             version: "", homeDirectory: "/h", now: .now, timeZone: Self.seoul).accounts.first?.loginSync
    }

    @Test func theLinesWithoutAKeyPointToTheKeyAndTheDeadline() {
        #expect(row(.shared(macs: ["MacBook Air"], behind: 0), sharing: false, key: .off)?.status
            == "MacBook Air에도 이 로그인이 있어요. 설정에서 같은 키를 넣어 주세요.")
        #expect(row(.shared(macs: ["MacBook Air", "Mac mini"], behind: 1), sharing: false, key: .off)?.status
            == "다른 Mac 2대에도 이 로그인이 있어요. 설정에서 같은 키를 넣어 주세요.")
        // 2026-12-20 05:10 UTC, 14:10 in Seoul: Codex renews five minutes before.
        let expiry = Date(timeIntervalSince1970: 1_797_743_400)
        #expect(row(.behind(macID: "m", macName: "MacBook Air"), sharing: false, key: .off, expiresAt: expiry)?.status
            == "MacBook Air에서 갱신한 로그인을 받으려면 설정에서 같은 키를 넣어 주세요. 12월 20일 14:05까지 받지 못하면 로그인이 끊길 수 있어요.")
        #expect(row(.behind(macID: "m", macName: "MacBook Air"), sharing: false, key: .off)?.status
            == "MacBook Air에서 갱신한 로그인을 받으려면 설정에서 같은 키를 넣어 주세요. 만료 전에 받지 못하면 로그인이 끊길 수 있어요.")
        // On, but no key yet: the same words, and the receive switch stays.
        let noKey = row(.shared(macs: ["MacBook Air"], behind: 0), sharing: true, key: .missing)
        #expect(noKey?.status?.hasPrefix("MacBook Air에도 이 로그인이 있어요.") == true)
        #expect(noKey?.offersReceives == true)
        // With the key the lines are as before.
        #expect(row(.shared(macs: ["MacBook Air"], behind: 0), sharing: true, key: .ready)?.status == "다른 Mac 1대와 같은 로그인을 쓰고 있어요.")
        #expect(row(.behind(macID: "m", macName: "MacBook Air"), sharing: true, key: .ready)?.status
            == "MacBook Air에서 갱신한 로그인을 아직 받지 못했어요. 그때까지 이 Mac은 로그인을 갱신하지 않아요.")
        // Off and alone: no section at all.
        #expect(row(.alone, sharing: false, key: .off) == nil)
    }

    @Test func theICloudSyncCardNamesTheFingerprints() {
        #expect(SettingsMacTotals.confirmDetails == [
            "올리는 것: 토큰 수, Mac 이름·앱 버전·노트북 여부, Codex 로그인 지문(되돌릴 수 없는 해시)",
            "올리지 않는 것: 로그인 정보(키를 넣은 Mac끼리 주고받는 암호화된 로그인 제외), 이메일, 프롬프트, 경로",
        ])
    }
}
