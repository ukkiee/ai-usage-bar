import Foundation
import Testing
@testable import UsageCore

/// The consent to Sync carried between Macs (ADR 0011): another Mac's mark is
/// taken only with a tag made with the key of the token this Mac holds now.
/// `ahead` renewed r1 to r2 on its own; `behind` still holds r1.
@Suite(.serialized) struct LoginSyncConsentTagTests {
    let ahead = SyncMac(uuid: "AAAAAAAA-0000-0000-0000-000000000001", name: "책상 Mac")
    let behind = SyncMac(uuid: "BBBBBBBB-0000-0000-0000-000000000002", name: "노트북")

    func rounds(_ count: Int, until done: () -> Bool = { false }) async {
        for _ in 0..<count {
            for mac in [ahead, behind] {
                mac.advance(minutes: 5)
                await mac.round()
            }
            ahead.send(to: behind)
            behind.send(to: ahead)
            if done() { return }
        }
    }

    func consentOn(_ mac: SyncMac) -> Bool {
        if case .mark(let mark) = mac.consent { return mark.on }
        return false
    }

    /// `ahead` at r2 with r1 in its lineage and key ring; `behind` at r1.
    func aheadByOne() async throws {
        ahead.login(refresh: "r1", daysLeft: 8)
        try ahead.iCloudSync()
        await ahead.round()
        ahead.login(refresh: "r2", daysLeft: 8)
        behind.login(refresh: "r1", daysLeft: 8)
        try behind.iCloudSync()
    }

    @Test func aPressOnTheMacAheadIsTakenByTheMacBehindWhichThenTakesTheLogin() async throws {
        try await aheadByOne()
        try ahead.pressSync()

        await rounds(6) { behind.storedRefresh == "r2" }

        #expect(consentOn(behind))
        #expect(behind.storedRefresh == "r2")
        #expect(behind.tokenRequests == 0)
        #expect(SettingsStore(environment: behind.machine.environment).load().codexLoginSync == false)
    }

    /// The Mac ahead cannot check a tag made with r1, a token it moved past:
    /// it keeps offering "Sync", seals nothing, and the Mac behind takes nothing.
    @Test func aPressOnTheMacBehindIsNotTakenByTheMacAhead() async throws {
        try await aheadByOne()
        try behind.pressSync()

        await rounds(4)
        let snapshot = await ahead.round()

        #expect(ahead.consent == .none)
        #expect(snapshot.loginSync?.consent == nil)
        #expect(ahead.settings(snapshot).general.loginSync.stage == .offer)
        #expect(ahead.entry?.sealed == [])
        #expect(behind.storedRefresh == "r1")
    }

    @Test func syncAndStopSyncingPassBetweenMacsAtTheSameHead() async throws {
        for mac in [ahead, behind] {
            mac.login(refresh: "r1", daysLeft: 8)
            try mac.iCloudSync()
        }
        try ahead.pressSync()
        await rounds(2)
        #expect(consentOn(behind))

        behind.advance(minutes: 1)
        try await behind.stopSync()
        await rounds(2)

        #expect(!consentOn(ahead))
        #expect(ahead.consent != .none)
    }

    /// Someone holding r1, a token both Macs moved past, and able to write
    /// the folder, can neither turn Sync on nor off.
    @Test func aConsentTaggedOnlyWithATokenEveryMacMovedPastIsTakenByNone() async throws {
        for mac in [ahead, behind] {
            mac.login(refresh: "r1", daysLeft: 8)
            try mac.iCloudSync()
            await mac.round()
            mac.login(refresh: "r2", daysLeft: 8)
        }
        func forge(_ on: Bool, at: Date) throws {
            let forged = LoginSyncRecord(macID: "0000000000000003", macName: "작은 Mac", writtenAt: at, loginChain: LoginSyncRecord.chain,
                                         consent: LoginSyncConsentMark(on: on, at: at), pressed: on,
                                         logins: [LoginSyncEntry(identity: SyncMac.identity, receives: true, head: sha("r1"), lineage: [], accessExpiresAt: nil)])
                .tagged(with: ["r1"])
            for mac in [ahead, behind] { try mac.put(forged) }
        }

        try forge(true, at: ahead.machine.clock.now())
        await rounds(2)
        #expect(ahead.consent == .none)
        #expect(behind.consent == .none)

        try ahead.pressSync()
        await rounds(2)
        #expect(consentOn(ahead) && consentOn(behind))
        try forge(false, at: ahead.machine.clock.now().addingTimeInterval(60))
        await rounds(2)
        #expect(consentOn(ahead))
        #expect(consentOn(behind))
    }

    /// A login put back to a token it had moved past holds a spent token:
    /// a tag made with that token proves nothing.
    @Test func aRewoundMacTakesNoConsentTaggedWithItsSpentToken() async throws {
        let lineage = LoginLineage(environment: behind.machine.environment)
        for token in ["r1", "r2"] { _ = lineage.observe(home: behind.home, identity: SyncMac.identity, head: sha(token)) }
        behind.login(refresh: "r1", daysLeft: 8)
        try behind.iCloudSync()
        try behind.put(LoginSyncRecord(
            macID: "0000000000000003", macName: "작은 Mac", writtenAt: behind.machine.clock.now(), loginChain: LoginSyncRecord.chain,
            consent: LoginSyncConsentMark(on: true, at: behind.machine.clock.now()), pressed: true,
            logins: [LoginSyncEntry(identity: SyncMac.identity, receives: true, head: sha("r1"), lineage: [], accessExpiresAt: nil)]
        ).tagged(with: ["r1"]))

        let snapshot = await behind.round()

        #expect(snapshot.loginSync?.consent == nil)
        #expect(behind.consent == .none)
    }

    enum Tamper: CaseIterable { case value, time, identity, untagged }

    /// A real file of the Mac ahead with its consent changed after it was
    /// tagged, or as an app before tags writes it, is not taken.
    @Test(arguments: Tamper.allCases)
    func aConsentChangedAfterItWasTaggedIsNotTaken(_ tamper: Tamper) async throws {
        for mac in [ahead, behind] {
            mac.login(refresh: "r1", daysLeft: 8)
            try mac.iCloudSync()
        }
        try ahead.pressSync()
        await ahead.round()
        var file = try #require(ahead.rawFile)
        var logins = try #require(file["logins"] as? [[String: Any]])
        var consents = try #require(file["syncConsents"] as? [String: [String: Any]])
        var mark = try #require(consents[SyncMac.identity])
        switch tamper {
        case .value: mark["on"] = false
        case .time: mark["at"] = (mark["at"] as! Double) + 1
        case .identity:
            // The tags and the consent moved to a login of another account, held here too.
            let other = LoginIdentity.codex(idToken: SyncMac.idToken(user: "user-2"))!
            logins[0]["identity"] = other
            consents[SyncMac.identity] = nil
            consents[other] = mark
            behind.login(refresh: "r1", daysLeft: 8, user: "user-2")
        case .untagged: logins[0]["syncTags"] = nil
        }
        if tamper != .identity { consents[SyncMac.identity] = mark }
        file["syncConsents"] = consents
        file["logins"] = logins
        behind.putRaw(String(decoding: try JSONSerialization.data(withJSONObject: file), as: UTF8.self), macID: ahead.macID)

        let snapshot = await behind.round()

        #expect(behind.consent == .none)
        #expect(snapshot.loginSync?.consent == nil)
    }

    /// A Mac where "Sync" was pressed before token keys keeps syncing, but no
    /// other Mac takes that consent: it has no time and no tag.
    @Test func anInheritedConsentStandsOnItsOwnMacAlone() async throws {
        for mac in [ahead, behind] {
            mac.login(refresh: "r1", daysLeft: 8)
            try mac.iCloudSync()
        }
        _ = try SettingsStore(environment: ahead.machine.environment).update { $0.codexLoginSync = true }

        await rounds(3)
        let here = await ahead.round()
        let there = await behind.round()

        #expect(here.loginSync?.consent == .inherited)
        #expect(there.loginSync?.consent == nil)
        #expect(behind.consent == .none)
        #expect((ahead.rawFile?["logins"] as? [[String: Any]])?.first?["syncTags"] == nil)
    }
}
