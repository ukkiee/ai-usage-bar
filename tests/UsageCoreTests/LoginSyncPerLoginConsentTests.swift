import Foundation
import Testing
@testable import UsageCore

/// The consent to Sync is each login's own, by Login Identity (ADR 0011): a
/// tag checked for one login lets no other login's consent stand, and
/// sealing, taking and early renewal each go by the consent of their own
/// login. The one button still marks every login it speaks of.
@Suite(.serialized) struct LoginSyncPerLoginConsentTests {
    let source = SyncMac(uuid: "AAAAAAAA-0000-0000-0000-000000000001", name: "책상 Mac")
    let receiver = SyncMac(uuid: "BBBBBBBB-0000-0000-0000-000000000002", name: "노트북")
    let a = SyncMac.identity
    let b = LoginIdentity.codex(idToken: SyncMac.idToken(user: "user-2"))!
    let on = LoginSyncConsentMark(on: true, at: Date(timeIntervalSince1970: 1_796_000_000))
    let work = ".codex-work"

    func entry(_ identity: String, _ token: String, lineage: [String] = []) -> LoginSyncEntry {
        LoginSyncEntry(identity: identity, receives: true, head: sha(token), lineage: lineage.map(sha), accessExpiresAt: nil)
    }

    func key(_ token: String, _ identity: String) -> LoginTokenKey { LoginTokenKey(refreshToken: token, identity: identity) }

    func head(_ token: String, _ identity: String) -> LoginSyncConsentTag.Head {
        LoginSyncConsentTag.Head(identity: identity, head: sha(token), key: key(token, identity))
    }

    func rounds(_ count: Int, until done: () -> Bool = { false }) async {
        for _ in 0..<count {
            for mac in [source, receiver] {
                mac.advance(minutes: 5)
                await mac.round()
            }
            source.send(to: receiver)
            receiver.send(to: source)
            if done() { return }
        }
    }

    func press(_ mac: SyncMac, _ on: Bool, _ identities: Set<String>) throws {
        _ = try LoginSyncConsent(environment: mac.machine.environment).press(on, identities: identities, settings: SettingsStore(environment: mac.machine.environment))
    }

    func kept(_ mac: SyncMac) -> [String: LoginSyncConsentMark]? {
        guard case .kept(let kept) = LoginSyncConsent(environment: mac.machine.environment).load() else { return nil }
        return kept.logins
    }

    // MARK: A tag stands for its own login

    /// Login A's tag is good, made with the token this Mac holds; the file
    /// says login B is on too and carries A's tag in B's place.
    @Test func aTagOfOneLoginLetsNoOtherLoginsConsentStand() {
        var file = LoginSyncRecord(macID: "0000000000000003", macName: "작은 Mac", writtenAt: on.at, loginChain: LoginSyncRecord.chain,
                                   consents: [a: on, b: on], pressed: [a, b], logins: [entry(a, "a1"), entry(b, "b1")])
        let tagOfA = LoginSyncConsentTag.make(on, identity: a, key: key("a1", a))
        file.logins[0].consentTags = [sha("a1"): tagOfA]
        file.logins[1].consentTags = [sha("a1"): tagOfA, sha("b2"): LoginSyncConsentTag.make(on, identity: b, key: key("a1", a))]

        let checked = file.checked(by: [head("a1", a), head("b2", b)])

        #expect(checked.consents == [a: on])
        #expect(checked.pressed == [a])
    }

    /// Someone who can write the folder and holds login A's token now and
    /// login B's old one writes a file that turns Sync on for both, tagged
    /// with A's token, and says it is behind on B: B is not turned on here,
    /// and its login is not sealed for B's old token.
    @Test func aConsentTaggedForOneLoginNeverSealsAnother() async throws {
        let mac = receiver
        mac.login(refresh: "a1", daysLeft: 8)
        mac.login(refresh: "b1", daysLeft: 8, user: "user-2", folder: work)
        try mac.iCloudSync()
        await mac.round()
        mac.login(refresh: "b2", daysLeft: 8, user: "user-2", folder: work)
        await mac.round()
        let now = mac.machine.clock.now()
        try mac.put(LoginSyncRecord(
            macID: "0000000000000003", macName: "작은 Mac", writtenAt: now, loginChain: LoginSyncRecord.chain,
            consents: [a: LoginSyncConsentMark(on: true, at: now), b: LoginSyncConsentMark(on: true, at: now)], pressed: [a, b],
            logins: [entry(a, "a1"), entry(b, "b1")]
        ).tagged(with: ["a1", "b1"]))

        mac.advance(minutes: 5)
        await mac.round()
        mac.advance(minutes: 5)
        let snapshot = await mac.round()

        #expect(snapshot.loginSync?.consents[b] == nil)
        #expect(kept(mac)?[b] == nil)
        #expect(mac.record?.logins.first { $0.identity == b }?.sealed == [])
        // A's consent stands: that tag was made with the token this Mac holds.
        #expect(snapshot.loginSync?.consents[a]?.on == true)
    }

    // MARK: Each login by its own consent

    /// Two logins on both Macs, Sync on for A alone: A is sealed and taken,
    /// B is neither.
    @Test func aLoginIsSealedOnlyWhileItsOwnConsentIsOn() async throws {
        for mac in [source, receiver] {
            mac.login(refresh: "a1", daysLeft: 8)
            mac.login(refresh: "b1", daysLeft: 8, user: "user-2", folder: work)
            try mac.iCloudSync()
        }
        try press(source, true, [a])
        await rounds(2)
        source.login(refresh: "a2", daysLeft: 10)
        source.login(refresh: "b2", daysLeft: 10, user: "user-2", folder: work)

        await rounds(6) { receiver.storedRefresh == "a2" }
        await rounds(2)

        #expect(receiver.storedRefresh == "a2")
        #expect(source.record?.logins.first { $0.identity == b }?.sealed == [])
        let workAuth = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: receiver.machine.path(work) + "/auth.json"))) as! [String: Any]
        #expect((workAuth["tokens"] as? [String: Any])?["refresh_token"] as? String == "b1")
    }

    /// A login sealed for this Mac is taken only with a consent of its own
    /// Login Identity, and renewed early only by that consent.
    @Test func takingAndEarlyRenewalGoByTheLoginsOwnConsent() throws {
        let mac = receiver
        mac.login(refresh: "b1", daysLeft: 3, user: "user-2")
        let renewed = try #require(SealedLogin(tokens: [
            "access_token": Codex.jwt(exp: mac.now + 10 * 86_400, tag: "b2"), "refresh_token": "b2", "id_token": SyncMac.idToken(user: "user-2"),
        ]))
        let aheadID = "1111111111111111"
        var ahead = LoginSyncRecord(macID: aheadID, macName: "책상 Mac", writtenAt: mac.machine.clock.now(), loginChain: LoginSyncRecord.chain,
                                    logins: [entry(b, "b2", lineage: ["b1"])])
        ahead.logins[0].sealed = [SealedFor(from: sha("b1"), login: try LoginSeal.seal(renewed, key: key("b1", b), macID: aheadID, identity: b, to: sha("b2"), from: sha("b1")))]
        let holder = LoginSyncRecord(macID: aheadID, macName: "책상 Mac", writtenAt: mac.machine.clock.now(), loginChain: LoginSyncRecord.chain,
                                     logins: [entry(b, "b1")])
        func prepare(_ consents: [String: LoginSyncConsentMark], others: [LoginSyncRecord]) throws -> LoginSyncRound.Prepared {
            var account = AccountSnapshot(provider: .codex, home: mac.home, name: "codex", isDefault: true)
            account.loginIdentity = b
            let auth = try #require(CodexAuth.read(home: mac.home, files: mac.machine.files))
            let round = LoginSyncRound(consents: consents, macID: mac.macID, others: others, fresh: true, settled: true)
            return round.prepare(account, auth: auth, mayWrite: true, environment: mac.machine.environment)
        }
        let otherLoginOn = [a: LoginSyncConsentMark(on: true, at: mac.machine.clock.now())]

        // Early renewal: this Mac is second in mac id order, so it receives.
        #expect(try prepare(otherLoginOn, others: [holder]).margin == CodexTokenRefresh.margin)
        #expect(try prepare([b: LoginSyncConsentMark(on: true, at: mac.machine.clock.now())], others: [holder]).margin == LoginSyncPlan.receiverMargin)

        // Taking.
        #expect(try prepare(otherLoginOn, others: [ahead]).auth.refreshToken == "b1")
        #expect(mac.storedRefresh == "b1")
        #expect(try prepare([b: LoginSyncConsentMark(on: false, at: mac.machine.clock.now())], others: [ahead]).auth.refreshToken == "b2")
        #expect(mac.storedRefresh == "b2")
    }

    // MARK: One button for every login

    func account(_ home: String, _ identity: String, shared: Bool) -> AccountSnapshot {
        var account = AccountSnapshot(provider: .codex, home: home, name: (home as NSString).lastPathComponent.replacingOccurrences(of: ".", with: ""), isDefault: home == "/h/.codex")
        account.loginIdentity = identity
        account.loginSync = shared ? .shared(macs: ["MacBook Air"], behind: 0) : .alone
        return account
    }

    func model(_ consents: [String: LoginSyncConsentMark], workShared: Bool = true, pressed: Bool = false) -> SettingsModel {
        let state = LoginSyncState(status: .ready, consents: consents, peers: [LoginSyncPeer(name: "MacBook Air")])
        return SettingsModel(snapshot: Snapshot(accounts: [account("/h/.codex", a, shared: true), account("/h/.codex-work", b, shared: workShared)], loginSync: state),
                             settings: AppSettings(macTotals: true, codexLoginSync: pressed), launchAtLogin: false, version: "", homeDirectory: "/h", now: .now)
    }

    /// "Sync" stays while any login another Mac holds is not on, and marks
    /// them all; "Stop Syncing" marks every login on. The lines say which.
    @Test func theBlockSaysWhichLoginsAreOnAndTheButtonMarksThemAll() {
        let none = model([:]).general.loginSync
        #expect(none.stage == .offer)
        #expect(none.button == .sync)
        #expect(none.targets == [a, b])
        #expect(none.lines.map(\.text) == ["MacBook Air에도 같은 로그인이 있어요. 동기화하면 로그인이 끊기지 않아요."])

        let some = model([a: on], pressed: true)
        #expect(some.general.loginSync.stage == .offer)
        #expect(some.general.loginSync.button == .sync)
        #expect(some.general.loginSync.targets == [a, b])
        #expect(some.general.loginSync.lines.map(\.text) == ["codex-work 계정은 아직 동기화하지 않아요. 동기화하면 로그인이 끊기지 않아요."])
        #expect(some.account("/h/.codex")?.loginSync?.status == "다른 Mac 1대와 동기화하고 있어요.")
        #expect(some.account("/h/.codex-work")?.loginSync?.status == "MacBook Air에도 이 로그인이 있어요. 설정에서 동기화해 주세요.")

        let all = model([a: on, b: on], pressed: true).general.loginSync
        #expect(all.stage == .on)
        #expect(all.button == .stopSyncing)
        #expect(all.targets == [a, b])
        #expect(all.lines.map(\.text) == ["동기화하고 있어요."])

        // A login no other Mac holds is not offered; one on is stopped.
        let alone = model([a: on], workShared: false, pressed: true).general.loginSync
        #expect(alone.stage == .on)
        #expect(alone.targets == [a])
    }

    @Test func pressingMarksEveryLoginNamedAndStopMarksEveryLoginOn() throws {
        let mac = receiver
        try mac.iCloudSync()
        try press(mac, true, [a, b])
        #expect(kept(mac)?.mapValues(\.on) == [a: true, b: true])

        mac.advance(minutes: 1)
        try press(mac, false, [a])

        #expect(kept(mac)?.mapValues(\.on) == [a: false, b: false])
    }

    // MARK: The files

    /// "Sync" pressed before ADR 0011 stands for every login with no mark of
    /// its own, after a mark for another login came, until the next press.
    @Test func anInheritedConsentStandsForEachLoginUntilAPress() throws {
        let mac = receiver
        try mac.iCloudSync()
        let consent = LoginSyncConsent(environment: mac.machine.environment)
        let off = LoginSyncConsentMark(on: false, at: mac.machine.clock.now().addingTimeInterval(-60))

        #expect(consent.merge([[a: off]], held: [a, b], pressed: true).marks == [a: off, b: .inherited])
        #expect(consent.merge([], held: [a, b], pressed: true).marks == [a: off, b: .inherited])

        try press(mac, true, [a])
        #expect(consent.merge([], held: [a, b], pressed: true).marks[b] == nil)
    }

    @Test func eachLoginsConsentReadsBackAndOneFarAheadIsLeftOutAlone() throws {
        let writtenAt = on.at
        let record = LoginSyncRecord(macID: "0000000000000003", macName: "작은 Mac", writtenAt: writtenAt, loginChain: LoginSyncRecord.chain,
                                     consents: [a: on, b: LoginSyncConsentMark(on: false, at: writtenAt)], pressed: [a],
                                     logins: [entry(a, "a1"), entry(b, "b1")])
        #expect(LoginSyncCoding.decode(try LoginSyncCoding.encode(record), now: writtenAt) == .record(record))

        var ahead = record
        ahead.consents[a] = LoginSyncConsentMark(on: true, at: writtenAt.addingTimeInterval(LoginSyncPlan.clockSkew + 60))
        guard case .record(let read) = LoginSyncCoding.decode(try LoginSyncCoding.encode(ahead), now: writtenAt) else {
            Issue.record("a file with one consent far ahead did not read")
            return
        }
        #expect(read.consents == [b: record.consents[b]!])
        #expect(read.pressed.isEmpty)

        // A consent of a Login Identity no login in the file is of.
        var stray = record
        stray.consents[sha("someone else")] = on
        guard case .unreadable = LoginSyncCoding.decode(try LoginSyncCoding.encode(stray), now: writtenAt) else {
            Issue.record("read a consent of a login the file does not hold")
            return
        }
    }
}
