import CryptoKit
import Foundation
import Testing
@testable import UsageCore

/// The pieces of Login Sync on their own: the token key, the seal, the file
/// format and its older readers, the lineage, where a login stands and who renews early.
@Suite struct LoginSyncPartsTests {
    let machine = FakeMachine()
    let identity = SyncMac.identity
    let macID = "0123456789abcdef"

    var login: SealedLogin {
        SealedLogin(tokens: ["access_token": "a", "refresh_token": "r2", "id_token": SyncMac.idToken(), "account_id": "acct-1", "last_refresh": "2026-12-01T00:00:00Z"])!
    }

    // MARK: Token key and seal

    @Test func aTokenKeyComesFromTheTokenAndTheLoginIdentityAlone() {
        let key = LoginTokenKey(refreshToken: "r1", identity: identity)
        #expect(key == LoginTokenKey(refreshToken: "r1", identity: identity))
        #expect(key != LoginTokenKey(refreshToken: "r2", identity: identity))
        #expect(key != LoginTokenKey(refreshToken: "r1", identity: sha("someone else")))
        #expect(key.bytes.count == 32)
        // HKDF-SHA256 of the token: not its fingerprint, which is in iCloud Drive.
        #expect(key.bytes != Data(SHA256.hash(data: Data("r1".utf8))))
    }

    @Test func aSealedLoginOpensWithTheKeyOfTheTokenItIsSealedForOnly() throws {
        let r1 = LoginTokenKey(refreshToken: "r1", identity: identity)
        let sealed = try LoginSeal.seal(login, key: r1, macID: macID, identity: identity, to: sha("r2"), from: sha("r1"))

        #expect(LoginSeal.open(sealed, key: r1, macID: macID, identity: identity, to: sha("r2"), from: sha("r1")) == login)
        // The wrong token.
        #expect(LoginSeal.open(sealed, key: LoginTokenKey(refreshToken: "r0", identity: identity), macID: macID, identity: identity, to: sha("r2"), from: sha("r1")) == nil)
        // Moved to another Mac's file, another login, or another fingerprint.
        #expect(LoginSeal.open(sealed, key: r1, macID: "fedcba9876543210", identity: identity, to: sha("r2"), from: sha("r1")) == nil)
        #expect(LoginSeal.open(sealed, key: r1, macID: macID, identity: sha("other"), to: sha("r2"), from: sha("r1")) == nil)
        #expect(LoginSeal.open(sealed, key: r1, macID: macID, identity: identity, to: sha("r2"), from: sha("r0")) == nil)
        #expect(LoginSeal.open(sealed, key: r1, macID: macID, identity: identity, to: sha("r3"), from: sha("r1")) == nil)
    }

    @Test func aSealedLoginWhoseTokenIsNotItsHeadIsRefused() throws {
        let r1 = LoginTokenKey(refreshToken: "r1", identity: identity)
        let sealed = try LoginSeal.seal(login, key: r1, macID: macID, identity: identity, to: sha("r3"), from: sha("r1"))

        #expect(LoginSeal.open(sealed, key: r1, macID: macID, identity: identity, to: sha("r3"), from: sha("r1")) == nil)
    }

    @Test func theKeyRingIsOwnerOnlyAndKeepsTheLineagesKeys() throws {
        let ring = LoginKeyRing(environment: machine.environment)
        for token in ["r1", "r2", "r3"] {
            try ring.keep(home: "/h", identity: identity, head: sha(token), key: LoginTokenKey(refreshToken: token, identity: identity))
        }
        try ring.keep(home: "/h", identity: identity, head: sha("r3"), key: LoginTokenKey(refreshToken: "r3", identity: identity), keep: [sha("r2")])

        #expect(ring.key(home: "/h", identity: identity, head: sha("r2")) == LoginTokenKey(refreshToken: "r2", identity: identity))
        #expect(ring.key(home: "/h", identity: identity, head: sha("r1")) == nil)
        #expect(ring.key(home: "/h", identity: sha("someone else"), head: sha("r2")) == nil)
        let mode = try FileManager.default.attributesOfItem(atPath: ring.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let text = try String(contentsOfFile: ring.path, encoding: .utf8)
        #expect(!text.contains("\"r2\""))
    }

    @Test func theLatestConsentWinsAndATieIsOff() {
        let now = Date(timeIntervalSince1970: 300)
        let early = LoginSyncConsentMark(on: true, at: Date(timeIntervalSince1970: 100))
        let late = LoginSyncConsentMark(on: false, at: Date(timeIntervalSince1970: 200))
        #expect(LoginSyncConsentMark.latest([early, late, nil], now: now) == late)
        #expect(LoginSyncConsentMark.latest([nil, early], now: now) == early)
        #expect(LoginSyncConsentMark.latest([nil], now: now) == nil)
        #expect(LoginSyncConsentMark.latest([early, LoginSyncConsentMark(on: false, at: early.at)], now: now)?.on == false)
    }

    /// A mark from a clock up to 4 hours 15 minutes ahead is taken, one further
    /// ahead is not (ADR 0011), and a press is dated after the latest taken,
    /// by whole seconds as the files carry them.
    @Test func aConsentFarAheadIsNotTakenAndAPressComesAfterTheLatest() {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let off = LoginSyncConsentMark(on: false, at: now)
        let near = LoginSyncConsentMark(on: true, at: now.addingTimeInterval((4 * 60 + 14) * 60))
        let far = LoginSyncConsentMark(on: true, at: now.addingTimeInterval((4 * 60 + 16) * 60))
        #expect(LoginSyncConsentMark.latest([off, near], now: now) == near)
        #expect(LoginSyncConsentMark.latest([off, far], now: now) == off)
        #expect(LoginSyncConsentMark.latest([far], now: now) == nil)

        let stop = LoginSyncConsentMark.press(false, now: now, after: near)
        #expect(LoginSyncConsentMark.latest([near, stop], now: now) == stop)
        #expect(LoginSyncConsentMark.press(false, now: now, after: far) == off)
        #expect(LoginSyncConsentMark.press(true, now: now, after: LoginSyncConsentMark(on: false, at: now.addingTimeInterval(-60))).at == now)
        let fraction = LoginSyncConsentMark(on: true, at: now.addingTimeInterval(0.2))
        let pressed = LoginSyncConsentMark.press(false, now: now.addingTimeInterval(0.7), after: fraction)
        #expect(pressed.at.timeIntervalSince1970.rounded(.down) > fraction.at.timeIntervalSince1970.rounded(.down))
    }

    // MARK: Consent tags

    /// HKDF-SHA256 of the token key for this use, then HMAC-SHA256 of the
    /// mark (ADR 0011), written out here apart from the app's code.
    func expectedTag(on: Bool, at: Int, identity: String, token: String) -> String {
        let tokenKey = LoginTokenKey(refreshToken: token, identity: identity)
        let tagKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: tokenKey.bytes), salt: Data("ai-usage-bar codex login sync consent tag".utf8),
                                           info: Data("1\n\(identity)".utf8), outputByteCount: 32)
        let message = "ai-usage-bar codex login sync consent 1\n\(on ? "on" : "off")\n\(at)\n\(identity)"
        return HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: tagKey).map { String(format: "%02x", $0) }.joined()
    }

    @Test func aConsentTagChecksTheValueTheTimeAndTheLoginIdentity() {
        let mark = LoginSyncConsentMark(on: true, at: Date(timeIntervalSince1970: 1_796_000_000.6))
        let key = LoginTokenKey(refreshToken: "r1", identity: identity)
        let tag = LoginSyncConsentTag.make(mark, identity: identity, key: key)

        #expect(tag == expectedTag(on: true, at: 1_796_000_000, identity: identity, token: "r1"))
        #expect(LoginSyncConsentTag.isValid(tag, for: mark, identity: identity, key: key))
        #expect(LoginSyncConsentTag.isValid(tag, for: LoginSyncConsentMark(on: true, at: Date(timeIntervalSince1970: 1_796_000_000)), identity: identity, key: key))
        #expect(!LoginSyncConsentTag.isValid(tag, for: LoginSyncConsentMark(on: false, at: mark.at), identity: identity, key: key))
        #expect(!LoginSyncConsentTag.isValid(tag, for: LoginSyncConsentMark(on: true, at: mark.at.addingTimeInterval(1)), identity: identity, key: key))
        #expect(!LoginSyncConsentTag.isValid(tag, for: mark, identity: sha("someone else"), key: LoginTokenKey(refreshToken: "r1", identity: sha("someone else"))))
        #expect(!LoginSyncConsentTag.isValid(tag, for: mark, identity: sha("someone else"), key: key))
        #expect(!LoginSyncConsentTag.isValid(tag, for: mark, identity: identity, key: LoginTokenKey(refreshToken: "r2", identity: identity)))
        #expect(!LoginSyncConsentTag.isValid(tag.uppercased(), for: mark, identity: identity, key: key))
        #expect(!LoginSyncConsentTag.isValid(String(tag.dropLast()), for: mark, identity: identity, key: key))
        // The inherited consent of a Mac from before token keys gets no tag.
        #expect(LoginSyncConsentTag.tags(.inherited, identity: identity, keys: [sha("r1"): key]) == [:])
        #expect(LoginSyncConsentTag.tags(nil, identity: identity, keys: [sha("r1"): key]) == [:])
    }

    /// Another Mac's consent stands only with a tag for a head this Mac holds
    /// now, checked with that head's key: a Mac behind checks what a Mac ahead
    /// pressed, never the other way round, and a tag of a head every Mac has
    /// moved past is checked by none.
    @Test func aConsentStandsOnlyWithATagOfAHeadThisMacHoldsNow() {
        func head(_ token: String, identity: String? = nil) -> LoginSyncConsentTag.Head {
            let identity = identity ?? self.identity
            return LoginSyncConsentTag.Head(identity: identity, head: sha(token), key: LoginTokenKey(refreshToken: token, identity: identity))
        }
        var file = other("1111111111111111", head: "r2", lineage: ["r1"])
        file.consent = LoginSyncConsentMark(on: true, at: now)
        file.pressed = [identity]
        let ahead = file.tagged(with: ["r1", "r2"])

        #expect(ahead.checked(by: [head("r2")]) == ahead)
        #expect(ahead.checked(by: [head("r1")]) == ahead)
        #expect(ahead.checked(by: [head("r3")]).consent == nil)
        #expect(ahead.checked(by: [head("r3")]).pressed.isEmpty)
        #expect(ahead.checked(by: [head("r3"), head("r2")]).consent == file.consent)
        #expect(ahead.checked(by: []).consent == nil)
        #expect(ahead.checked(by: [head("r2", identity: sha("someone else"))]).consent == nil)
        // Only the key of a head this Mac moved past.
        #expect(file.tagged(with: ["r1"]).checked(by: [head("r2")]).consent == nil)
        // Untagged, as from before tags.
        #expect(file.checked(by: [head("r2")]).consent == nil)
        // A tag put under another fingerprint.
        var moved = ahead
        moved.logins[0].consentTags = [sha("r2"): ahead.logins[0].consentTags[sha("r1")]!]
        #expect(moved.checked(by: [head("r2")]).consent == nil)
        // A mark changed after it was tagged.
        var changed = ahead
        changed.consent = LoginSyncConsentMark(on: false, at: now)
        #expect(changed.checked(by: [head("r2")]).consent == nil)
    }

    // MARK: The file

    var record: LoginSyncRecord {
        LoginSyncRecord(
            macID: macID, macName: "책상 Mac", writtenAt: Date(timeIntervalSince1970: 1_796_116_443), loginChain: LoginSyncRecord.chain,
            consent: LoginSyncConsentMark(on: true, at: Date(timeIntervalSince1970: 1_796_000_000)), pressed: true,
            logins: [LoginSyncEntry(identity: identity, receives: true, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: Date(timeIntervalSince1970: 1_796_200_000),
                                    sealed: [SealedFor(from: sha("r1"), login: "c2VhbGVk")], consentTags: [sha("r1"): sha("tag of r1"), sha("r2"): sha("tag of r2")])]
        )
    }

    @Test func aRecordReadsBackAsWritten() throws {
        #expect(LoginSyncCoding.decode(try LoginSyncCoding.encode(record), now: record.writtenAt) == .record(record))
    }

    @Test func aRecordWithABadFingerprintIsUnreadableWhole() throws {
        var bad = record
        bad.logins[0].sealed[0].from = "r1"
        guard case .unreadable = LoginSyncCoding.decode(try LoginSyncCoding.encode(bad), now: bad.writtenAt) else {
            Issue.record("read a record whose sealed login names no fingerprint")
            return
        }
    }

    /// A consent dated further ahead than a clock is let be off is left out
    /// as the file is read, with "pressed"; the logins in it still read, so
    /// the file still counts for where each login stands.
    @Test func aConsentFarAheadIsLeftOutAndTheRestOfTheFileReads() throws {
        var ahead = record
        ahead.consent = LoginSyncConsentMark(on: true, at: ahead.writtenAt.addingTimeInterval(LoginSyncPlan.clockSkew + 60))

        guard case .record(let read) = LoginSyncCoding.decode(try LoginSyncCoding.encode(ahead), now: ahead.writtenAt) else {
            Issue.record("a file with a consent far ahead did not read")
            return
        }
        #expect(read.consent == nil)
        #expect(read.pressed.isEmpty)
        #expect(read.logins == record.logins)
        var near = record
        near.consent = LoginSyncConsentMark(on: true, at: near.writtenAt.addingTimeInterval(LoginSyncPlan.clockSkew - 60))
        #expect(LoginSyncCoding.decode(try LoginSyncCoding.encode(near), now: near.writtenAt) == .record(near))
    }

    @Test(arguments: [LoginSyncCoding.mostConsentTags + 1, -1])
    func consentTagsOutOfBoundsMakeTheFileUnreadable(count: Int) throws {
        var bad = record
        bad.logins[0].consentTags = count < 0 ? [sha("r1"): "NOT HEX"] : Dictionary(uniqueKeysWithValues: (0..<count).map { (sha("r\($0)"), sha("t\($0)")) })
        guard case .unreadable = LoginSyncCoding.decode(try LoginSyncCoding.encode(bad), now: bad.writtenAt) else {
            Issue.record("read a file whose consent tags are out of bounds")
            return
        }
    }

    @Test func aNewerFormatIsToldApart() {
        #expect(LoginSyncCoding.decode(Data(#"{"format":2}"#.utf8), now: now) == .newerFormat)
    }

    /// A file from 0.7.0 to 0.9.x, with a key check and a key-sealed login or
    /// with neither, reads here as a Mac whose app knows no token keys.
    @Test(arguments: [true, false])
    func aFileFromAnOlderAppReads(withKey: Bool) throws {
        let text = olderAppFile(macID: macID, name: "노트북", writtenAt: 1_796_116_443, head: sha("r2"), lineage: [sha("r1")],
                                keyCheck: withKey ? "0123456789abcdef" : nil, sealed: withKey ? "c2VhbGVk" : nil)

        guard case .record(let read) = LoginSyncCoding.decode(Data(text.utf8), now: now) else {
            Issue.record("an older app's file did not read")
            return
        }
        #expect(!read.knowsChain)
        #expect(read.consent == nil)
        #expect(read.logins == [LoginSyncEntry(identity: identity, receives: true, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: nil)])
    }

    @Test func aKeyCheckThatIsThereMustStillBeOne() {
        let text = #"{"format":1,"macID":"0123456789abcdef","macName":"m","writtenAt":1796116443,"keyCheck":"nothex","logins":[]}"#
        guard case .unreadable = LoginSyncCoding.decode(Data(text.utf8), now: now) else {
            Issue.record("read a file whose key check is not 16 hex digits")
            return
        }
    }

    /// The decoder of 0.7.0 to 0.9.x (`LoginSyncRecord.swift` at v0.9.3), as it
    /// reads a file: the new fields are left out of it, and the fingerprints
    /// read as they were written.
    @Test func anOlderAppReadsTheNewFile() throws {
        struct OldFile: Decodable {
            var format: Int
            var macID: String
            var macName: String
            var writtenAt: Double
            var keyCheck: String?
            var logins: [Login]
            struct Login: Decodable {
                var identity: String
                var receives: Bool
                var head: String
                var lineage: [String]
                var accessExpiresAt: Double?
                var sealed: String?
            }
        }
        let data = try LoginSyncCoding.encode(record)
        let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(((raw["logins"] as? [[String: Any]])?.first?["syncTags"] as? [String: String])?.count == 2)

        let old = try JSONDecoder().decode(OldFile.self, from: data)

        #expect(old.format == 1)
        #expect(old.keyCheck == nil)
        #expect(old.logins.map(\.head) == [sha("r2")])
        #expect(old.logins.map(\.lineage) == [[sha("r1")]])
        #expect(old.logins.map(\.identity) == [identity])
        #expect(old.logins.map(\.sealed) == [nil])
    }

    // MARK: Lineage

    @Test func aChangedHeadGoesToTheLineage() {
        let lineage = LoginLineage(environment: machine.environment)
        _ = lineage.observe(home: "/h", identity: identity, head: sha("r1"))
        _ = lineage.observe(home: "/h", identity: identity, head: sha("r2"))

        let line = lineage.observe(home: "/h", identity: identity, head: sha("r3"))

        #expect(line == LoginLineage.Line(identity: identity, head: sha("r3"), lineage: [sha("r1"), sha("r2")]))
    }

    /// A head this home held before is a rewound login: the record keeps the
    /// newer heads as they were, so none of them is ever read as behind it.
    @Test func aRewoundHeadIsNotAddedToTheLineage() {
        let lineage = LoginLineage(environment: machine.environment)
        for token in ["r1", "r2", "r3"] { _ = lineage.observe(home: "/h", identity: identity, head: sha(token)) }

        let rewound = lineage.observe(home: "/h", identity: identity, head: sha("r2"))
        let after = lineage.observe(home: "/h", identity: identity, head: sha("r3"))

        #expect(rewound == LoginLineage.Line(identity: identity, head: sha("r2"), lineage: [sha("r1")], rewound: true))
        #expect(lineage.observe(home: "/h", identity: identity, head: sha("r1"))?.movedPast == [sha("r2")])
        #expect(after == LoginLineage.Line(identity: identity, head: sha("r3"), lineage: [sha("r1"), sha("r2")]))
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

    func other(_ id: String, head: String, lineage: [String], identity: String? = nil, chain: Bool = true, writtenAt: Date = Date(timeIntervalSince1970: 1_796_000_000)) -> LoginSyncRecord {
        LoginSyncRecord(macID: id, macName: id, writtenAt: writtenAt, loginChain: chain ? LoginSyncRecord.chain : nil,
                        logins: [LoginSyncEntry(identity: identity ?? self.identity, receives: false, head: sha(head), lineage: lineage.map(sha), accessExpiresAt: nil)])
    }

    var mine: LoginLineage.Line { LoginLineage.Line(identity: identity, head: sha("r2"), lineage: [sha("r1")]) }

    @Test func standingAgainstTheOtherMacs() {
        #expect(LoginSyncPlan.standing(of: mine, among: []).standing == .alone)
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r2", lineage: ["r1"])]).standing == .shared(macs: ["1111111111111111"], behind: 0))
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r1", lineage: [])]).standing == .shared(macs: ["1111111111111111"], behind: 1))
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r3", lineage: ["r1", "r2"])]).standing == .behind(macID: "1111111111111111", macName: "1111111111111111"))
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r2b", lineage: ["r1"])]).standing == .split)
        #expect(LoginSyncPlan.standing(of: mine, among: [other("1111111111111111", head: "r3", lineage: ["r2"], identity: sha("someone else"))]).standing == .alone)
        var rewound = mine
        rewound.rewound = true
        #expect(LoginSyncPlan.standing(of: rewound, among: []).standing == .rewound)
        #expect(LoginSyncPlan.standing(of: rewound, among: [other("1111111111111111", head: "r3", lineage: ["r1", "r2"])]).standing == .behind(macID: "1111111111111111", macName: "1111111111111111"))
    }

    @Test func aMacBehindLooksFirstToTheMacFurthestAhead() {
        let near = other("1111111111111111", head: "r3", lineage: ["r1", "r2"])
        let far = other("2222222222222222", head: "r4", lineage: ["r1", "r2", "r3"])

        let survey = LoginSyncPlan.survey(of: mine, among: [near, far])

        #expect(survey.standing == .behind(macID: "2222222222222222", macName: "2222222222222222"))
        #expect(survey.ahead.map(\.entry.head) == [sha("r4"), sha("r3")])
    }

    // MARK: Who renews early

    var now: Date { Date(timeIntervalSince1970: 1_796_000_000) }

    func margin(_ me: String, among others: [LoginSyncRecord], daysLeft: Double, consented: Bool = true, keyKept: Bool = true, settled: Bool = true,
                unread: Set<String> = [], line: LoginLineage.Line? = nil, consent: LoginSyncPlan.Consent? = nil, wasShared: Bool = false) -> TimeInterval? {
        let early = LoginSyncPlan.Early(consent: consent ?? (consented ? .on : .off), keyKept: keyKept, settled: settled, unread: unread,
                                        wasShared: wasShared, now: now)
        return LoginSyncPlan.refreshMargin(LoginSyncPlan.survey(of: line ?? mine, among: others), macID: me, early: early, expiresIn: daysLeft * 86_400)
    }

    @Test func howEarlyALoginIsRenewed() {
        let first = "0000000000000000", second = "2222222222222222"
        let holder = other("1111111111111111", head: "r2", lineage: ["r1"])
        // Alone, behind, split or rewound.
        #expect(margin(first, among: [], daysLeft: 4) == CodexTokenRefresh.margin)
        #expect(margin(first, among: [other("1111111111111111", head: "r3", lineage: ["r1", "r2"])], daysLeft: 4) == nil)
        #expect(margin(first, among: [other("1111111111111111", head: "r2b", lineage: ["r1"])], daysLeft: 4) == nil)
        // The lowest mac id is the source, until half a turn before the first receiver's turn.
        #expect(margin(first, among: [holder], daysLeft: 4) == LoginSyncPlan.sourceMargin)
        #expect(margin(first, among: [holder], daysLeft: 2.3) == LoginSyncPlan.sourceMargin)
        #expect(margin(first, among: [holder], daysLeft: 2.2) == CodexTokenRefresh.margin)
        #expect(margin(second, among: [holder], daysLeft: 1.9) == LoginSyncPlan.receiverMargin)
        // With Sync off, every copy renews as without Login Sync.
        #expect(margin(second, among: [holder], daysLeft: 1.9, consented: false) == CodexTokenRefresh.margin)
        // Not safe yet: the source waits for five minutes, a receiver for nothing.
        for (consented, keyKept, settled, unread) in [(true, false, true, Set<String>()), (true, true, false, []), (true, true, true, ["1111111111111111"])] {
            #expect(margin(first, among: [holder], daysLeft: 4, consented: consented, keyKept: keyKept, settled: settled, unread: unread) == CodexTokenRefresh.margin)
            #expect(margin(second, among: [holder], daysLeft: 1.9, consented: consented, keyKept: keyKept, settled: settled, unread: unread) == nil)
        }
    }

    /// A holder whose app knows no token keys, or whose clock runs more than
    /// half a turn ahead, turns early renewal off for this login.
    @Test func noEarlyRenewalWithAnOlderAppOrAClockAhead() {
        let first = "0000000000000000"
        let fine = other("1111111111111111", head: "r2", lineage: ["r1"], writtenAt: now)
        #expect(margin(first, among: [fine, other("2222222222222222", head: "r1", lineage: [], chain: false)], daysLeft: 4) == CodexTokenRefresh.margin)
        #expect(margin(first, among: [fine, other("2222222222222222", head: "r2", lineage: ["r1"], writtenAt: now.addingTimeInterval(LoginSyncPlan.clockSkew + 60))],
                       daysLeft: 4) == CodexTokenRefresh.margin)
        #expect(margin(first, among: [fine, other("2222222222222222", head: "r2", lineage: ["r1"], writtenAt: now.addingTimeInterval(LoginSyncPlan.clockSkew - 60))],
                       daysLeft: 4) == LoginSyncPlan.sourceMargin)
        // An older app holding another account's login is no holder.
        #expect(margin(first, among: [fine, other("2222222222222222", head: "r1", lineage: [], identity: sha("someone else"), chain: false)], daysLeft: 4) == LoginSyncPlan.sourceMargin)
    }

    /// Three Macs in mac id order B < A < C; A has never read B's file. A
    /// ranks first of the two it sees and B first of all three: were A to
    /// renew early, both would spend the same token.
    @Test func aMacWithAFileItCannotReadNeverRenewsEarly() {
        let b = "1111111111111111", a = "2222222222222222", c = "3333333333333333"
        let holder = { (id: String) in self.other(id, head: "r2", lineage: ["r1"]) }

        #expect(margin(b, among: [holder(a), holder(c)], daysLeft: 4) == LoginSyncPlan.sourceMargin)
        #expect(margin(a, among: [holder(c)], daysLeft: 4) == LoginSyncPlan.sourceMargin)
        #expect(margin(a, among: [holder(c)], daysLeft: 4, unread: [b]) == CodexTokenRefresh.margin)
        #expect(margin(c, among: [holder(a)], daysLeft: 1.9, unread: [b]) == nil)
        // Two Macs, B < A, A has never read B's file: A sees the login alone
        // and renews only at the app's own margin. B renewing early is not
        // seen from here (ADR 0011, one Mac cannot see the other's file).
        #expect(margin(a, among: [], daysLeft: 4, unread: [b]) == CodexTokenRefresh.margin)
        // Two Macs, A < C, C's file read earlier in this run but not as it is now.
        #expect(margin(a, among: [holder(c)], daysLeft: 4, unread: [c]) == CodexTokenRefresh.margin)
    }

    /// Without a fresh pass the files as last read still rank the holders:
    /// only the first renews, at the app's own margin, as when renewing early
    /// is not safe. A login once seen on another Mac that no file shows held
    /// now is not renewed, since that Mac may be its source.
    @Test func withoutAFreshPassOnlyTheFirstHolderRenews() {
        let first = "0000000000000000", second = "2222222222222222"
        let holder = other("1111111111111111", head: "r2", lineage: ["r1"])
        func unsure(_ me: String?, among others: [LoginSyncRecord], wasShared: Bool = false) -> TimeInterval? {
            LoginSyncPlan.unsureMargin(LoginSyncPlan.survey(of: mine, among: others), macID: me, wasShared: wasShared)
        }
        #expect(unsure(first, among: [holder]) == CodexTokenRefresh.margin)
        #expect(unsure(second, among: [holder]) == nil)
        #expect(unsure(second, among: [holder], wasShared: true) == nil)
        #expect(unsure(nil, among: [holder]) == nil)
        #expect(unsure(first, among: []) == CodexTokenRefresh.margin)
        #expect(unsure(first, among: [], wasShared: true) == nil)
        #expect(unsure(nil, among: []) == CodexTokenRefresh.margin)
        #expect(unsure(first, among: [other("1111111111111111", head: "r3", lineage: ["r1", "r2"])]) == nil)
    }

    /// Copies expire at the same moment: the Macs must never be free to renew
    /// at once, or two spend one token and the login splits. Each decides
    /// from the other Macs' files alone.
    @Test(arguments: [2, 3, 4])
    func macsHoldingALoginRenewOneAtATime(count: Int) {
        let ids = (1...count).map { String(repeating: String($0), count: 16) }
        let records = ids.map { other($0, head: "r2", lineage: ["r1"]) }
        let step: TimeInterval = 5 * 60
        var turns: [String: [TimeInterval]] = [:]
        for left in stride(from: 5.5 * 86_400, through: 0, by: -step) {
            var free: [String] = []
            for id in ids {
                guard let margin = margin(id, among: records.filter { $0.macID != id }, daysLeft: left / 86_400), left <= margin,
                      margin > CodexTokenRefresh.margin else { continue }
                free.append(id)
            }
            #expect(free.count <= 1, "\(free) free to renew with \(left / 3600) hours left")
            for id in free { turns[id, default: []].append(left) }
        }
        let ordered = ids.compactMap { id in turns[id].map { (first: $0.max()!, last: $0.min()!) } }
        #expect(ordered.count == min(count, 5))
        // A login renewed at the end of one window has hours, not minutes, to
        // reach the next Mac, and the last ends hours before Codex's five minutes.
        for (earlier, later) in zip(ordered, ordered.dropFirst()) {
            #expect(earlier.last - later.first >= 60 * 60)
        }
        #expect((ordered.last?.last ?? 0) >= 60 * 60)
    }

    /// One Mac's clock off by the most the clock check lets through, with
    /// every file as old as an early renewal reads one: the windows still
    /// open one at a time, an hour apart.
    @Test(arguments: [2, 3, 4], [1.0, -1.0])
    func aClockOffJustUnderTheCheckStillRenewsOneAtATime(count: Int, direction: Double) {
        let ids = (1...count).map { String(repeating: String($0), count: 16) }
        let offset = direction * (LoginSyncPlan.clockSkew + LoginSyncPlan.oldestFile)
        let step: TimeInterval = 5 * 60
        for skewed in ids {
            let clock = Dictionary(uniqueKeysWithValues: ids.map { ($0, $0 == skewed ? offset : 0) })
            var windows: [String: [TimeInterval]] = [:]
            for left in stride(from: 5.5 * 86_400, through: 0, by: -step) {
                var free: [String] = []
                for id in ids {
                    let records = ids.filter { $0 != id }.map { other($0, head: "r2", lineage: ["r1"], writtenAt: now.addingTimeInterval(clock[$0]! - LoginSyncPlan.oldestFile)) }
                    let early = LoginSyncPlan.Early(consent: .on, keyKept: true, settled: true, wasShared: true, now: now.addingTimeInterval(clock[id]!))
                    let expiresIn = left - clock[id]!
                    guard let margin = LoginSyncPlan.refreshMargin(LoginSyncPlan.survey(of: mine, among: records), macID: id, early: early, expiresIn: expiresIn),
                          expiresIn <= margin, margin > CodexTokenRefresh.margin else { continue }
                    free.append(id)
                }
                #expect(free.count <= 1, "\(free) free to renew with \(left / 3600) hours left, \(skewed) off by \(offset / 3600) hours")
                for id in free { windows[id, default: []].append(left) }
            }
            // Not caught by the check: every Mac keeps its window.
            #expect(windows.count == count)
            let spans = windows.values.map { (first: $0.max()!, last: $0.min()!) }.sorted { $0.first > $1.first }
            for (earlier, later) in zip(spans, spans.dropFirst()) {
                #expect(earlier.last - later.first >= 60 * 60, "\(skewed) off by \(offset / 3600) hours")
            }
        }
    }

    // MARK: Who a login is sealed for

    func waiting(_ before: [String: [LoginKeyRing.Waiting]], _ others: [LoginSyncRecord], fresh: Set<String>? = nil, consented: Bool = true) -> [String: [LoginKeyRing.Waiting]] {
        LoginSyncKeeper.waiting(LoginKeyRing.Entry(identity: identity, waiting: before), line: mine, others: others, fresh: fresh ?? Set(others.map(\.macID)),
                                consented: consented, now: now).waiting
    }

    @Test func aMacBehindIsSealedForUntilAFileShowsItCaughtUp() {
        let behind = other("1111111111111111", head: "r1", lineage: [])
        let found = waiting([:], [behind])
        #expect(found == ["1111111111111111": [LoginKeyRing.Waiting(head: sha("r1"), writtenAt: behind.writtenAt)]])
        // Not read as it is now (not downloaded, unreadable, gone): kept.
        #expect(waiting(found, [behind], fresh: []) == found)
        #expect(waiting(found, []) == found)
        // Caught up, or ahead: let go.
        #expect(waiting(found, [other("1111111111111111", head: "r2", lineage: ["r1"])]) == [:])
        #expect(waiting(found, [other("1111111111111111", head: "r3", lineage: ["r1", "r2"])]) == [:])
        // Not in this lineage, or an older app: never added.
        #expect(waiting([:], [other("1111111111111111", head: "elsewhere", lineage: [])]) == [:])
        #expect(waiting([:], [other("1111111111111111", head: "r1", lineage: [], chain: false)]) == [:])
        // Sync off: none added, one already behind kept.
        #expect(waiting([:], [behind], consented: false) == [:])
        #expect(waiting(found, [behind], consented: false) == found)
        // Gone for a month.
        let old = LoginKeyRing.Waiting(head: sha("r1"), writtenAt: now.addingTimeInterval(-31 * 86_400))
        #expect(waiting(["1111111111111111": [old]], []) == [:])
    }

    /// One Mac's file with two logins of this Login Identity (two Codex
    /// homes): every login of this lineage behind is sealed for, whichever
    /// comes first in the file, and the survey counts the same Mac behind.
    @Test(arguments: ["elsewhere", "r2"])
    func everyLoginOfAMacBehindIsSealedFor(firstHead: String) {
        let id = "1111111111111111"
        let first = LoginSyncEntry(identity: identity, receives: false, head: sha(firstHead), lineage: firstHead == "r2" ? [sha("r1")] : [], accessExpiresAt: nil)
        let behind = LoginSyncEntry(identity: identity, receives: false, head: sha("r1"), lineage: [], accessExpiresAt: nil)
        let record = LoginSyncRecord(macID: id, macName: id, writtenAt: now, loginChain: LoginSyncRecord.chain, logins: [first, behind])

        #expect(waiting([:], [record]) == [id: [LoginKeyRing.Waiting(head: sha("r1"), writtenAt: now)]])
        #expect(LoginSyncPlan.survey(of: mine, among: [record]).standing == .shared(macs: [id], behind: 1))
        // Behind at two fingerprints: sealed for both.
        let longer = LoginLineage.Line(identity: identity, head: sha("r3"), lineage: [sha("r1"), sha("r2")])
        let two = LoginSyncRecord(macID: id, macName: id, writtenAt: now, loginChain: LoginSyncRecord.chain,
                                  logins: [LoginSyncEntry(identity: identity, receives: false, head: sha("r2"), lineage: [sha("r1")], accessExpiresAt: nil), behind])
        let both = LoginSyncKeeper.waiting(LoginKeyRing.Entry(identity: identity), line: longer, others: [two], fresh: [id], consented: true, now: now).waiting
        #expect(both == [id: [LoginKeyRing.Waiting(head: sha("r1"), writtenAt: now), LoginKeyRing.Waiting(head: sha("r2"), writtenAt: now)]])
    }

    /// A ring written with one Mac behind per mac id reads with its keys.
    @Test func aRingWithOneMacBehindPerMacIDReads() throws {
        let text = #"{"/h":{"identity":"\#(identity)","keys":{"\#(sha("r1"))":"AAAA"},"waiting":{"1111111111111111":{"head":"\#(sha("r1"))","writtenAt":0}}}}"#
        let entries = try JSONDecoder().decode([String: LoginKeyRing.Entry].self, from: Data(text.utf8))
        #expect(entries["/h"]?.waiting == ["1111111111111111": [LoginKeyRing.Waiting(head: sha("r1"), writtenAt: Date(timeIntervalSinceReferenceDate: 0))]])
        #expect(entries["/h"]?.keys.count == 1)
    }

    /// With Sync off, a Mac already behind keeps the head and the date it had
    /// while Sync was on: newer files of it never put off its month, and one
    /// at another head of this lineage is let go rather than followed.
    @Test func offAMacBehindIsSealedForNoLongerThanAMonthAfterSyncWasLastOn() {
        let id = "1111111111111111"
        let then = LoginKeyRing.Waiting(head: sha("r1"), writtenAt: now.addingTimeInterval(-20 * 86_400))
        let lately = other(id, head: "r1", lineage: [], writtenAt: now)
        #expect(waiting([id: [then]], [lately], consented: false) == [id: [then]])
        #expect(waiting([id: [then]], [lately]) == [id: [LoginKeyRing.Waiting(head: sha("r1"), writtenAt: now)]])
        let lastOn = LoginKeyRing.Waiting(head: sha("r1"), writtenAt: now.addingTimeInterval(-(LoginSyncKeeper.forgottenAfter + 60)))
        #expect(waiting([id: [lastOn]], [lately], consented: false) == [:])

        let longer = LoginLineage.Line(identity: identity, head: sha("r3"), lineage: [sha("r1"), sha("r2")])
        let moved = other(id, head: "r2", lineage: ["r1"], writtenAt: now)
        func pass(consented: Bool) -> [String: [LoginKeyRing.Waiting]] {
            LoginSyncKeeper.waiting(LoginKeyRing.Entry(identity: identity, waiting: [id: [then]]), line: longer, others: [moved], fresh: [id],
                                    consented: consented, now: now).waiting
        }
        #expect(pass(consented: false) == [:])
        #expect(pass(consented: true) == [id: [LoginKeyRing.Waiting(head: sha("r2"), writtenAt: now)]])
    }

    /// A file dated a year ahead (a clock far ahead, or a made-up file) is
    /// counted from when it was first read, so it is forgotten a month later
    /// like any other, and stays forgotten while that same file is read again
    /// and again. A newer file of that Mac counts from when it is read.
    @Test func aMacBehindWithAFileDatedAheadIsForgottenAMonthAfterItWasSeen() {
        let id = "1111111111111111"
        let ahead = other(id, head: "r1", lineage: [], writtenAt: now.addingTimeInterval(365 * 86_400))
        func pass(_ kept: LoginKeyRing.Entry, _ record: LoginSyncRecord, day: Double) -> LoginKeyRing.Entry {
            LoginSyncKeeper.waiting(kept, line: mine, others: [record], fresh: [record.macID], consented: true, now: now.addingTimeInterval(day * 86_400))
        }
        var kept = pass(LoginKeyRing.Entry(identity: identity), ahead, day: 0)
        #expect(kept.waiting[id]?.map(\.writtenAt) == [now])
        for day in [10.0, 20.0, 29.0] {
            kept = pass(kept, ahead, day: day)
            #expect(kept.waiting[id]?.map(\.writtenAt) == [now], "day \(day)")
        }
        for day in [31.0, 31.01, 32.0, 90.0, 300.0] {
            kept = pass(kept, ahead, day: day)
            #expect(kept.waiting[id] == nil, "day \(day)")
        }
        let newer = other(id, head: "r1", lineage: [], writtenAt: now.addingTimeInterval(366 * 86_400))
        kept = pass(kept, newer, day: 301)
        #expect(kept.waiting[id]?.map(\.writtenAt) == [now.addingTimeInterval(301 * 86_400)])
    }

    /// A renewal keeps the key of its new token before auth.json holds it; a
    /// pass that read the old login meanwhile keeps that key, and drops only
    /// keys of neither its lineage nor the token on disk.
    @Test func aPassThatReadTheOldLoginKeepsTheKeyOfARenewal() throws {
        machine.makeCodexAccount(".codex", refreshToken: "r1")
        let home = machine.path(".codex")
        let ring = LoginKeyRing(environment: machine.environment)
        func key(_ token: String) -> LoginTokenKey { LoginTokenKey(refreshToken: token, identity: identity) }
        for token in ["r0", "r1"] { try ring.keep(home: home, identity: identity, head: sha(token), key: key(token)) }

        // The renewal is out and has kept the key of r2 (`CodexTokenRefresh.beforeSave`).
        let gate = RenewalGate.shared
        #expect(gate.enter(home))
        try ring.keep(home: home, identity: identity, head: sha("r2"), key: key("r2"))
        try ring.keep(home: home, identity: identity, head: sha("r1"), key: key("r1"), keep: [])
        #expect(ring.key(home: home, identity: identity, head: sha("r2")) == key("r2"))

        // auth.json holds r2 and the renewal is over; the pass still holds r1.
        machine.makeCodexAccount(".codex", refreshToken: "r2")
        gate.leave(home)
        try ring.keep(home: home, identity: identity, head: sha("r1"), key: key("r1"), keep: [])
        #expect(ring.key(home: home, identity: identity, head: sha("r2")) == key("r2"))
        #expect(ring.key(home: home, identity: identity, head: sha("r1")) == key("r1"))
        #expect(ring.key(home: home, identity: identity, head: sha("r0")) == nil)
    }
}
