import Foundation
import Testing
@testable import UsageCore

/// Login Sync renews a login at the app's own margin only when what it read
/// says this Mac holds it alone; what it could not read leaves the login to its
/// own Codex (ADR 0011). A Mac Login Sync never touched renews as before.
@Suite(.serialized) struct LoginSyncUnknownTests {
    let source = SyncMac(uuid: "AAAAAAAA-0000-0000-0000-000000000001", name: "책상 Mac")
    let mac = SyncMac(uuid: "BBBBBBBB-0000-0000-0000-000000000002", name: "노트북")
    let identity = SyncMac.identity
    /// Left on a login that the app renews only at its own margin.
    let minutesLeft = 8.0

    /// Another Mac's file holding a login at `head` (a fingerprint).
    func holder(_ id: String = "1111111111111111", head: String, lineage: [String] = [], identity: String? = nil) -> LoginSyncRecord {
        LoginSyncRecord(macID: id, macName: id, writtenAt: mac.machine.clock.now(), loginChain: LoginSyncRecord.chain, consent: nil,
                        logins: [LoginSyncEntry(identity: identity ?? self.identity, receives: false, head: head, lineage: lineage, accessExpiresAt: nil)])
    }

    func round(_ others: [LoginSyncRecord], unread: Set<String> = [], consentUnread: Bool = false) -> LoginSyncRound {
        LoginSyncRound(consents: [:], consentUnread: consentUnread, macID: mac.macID, others: others, unread: unread, fresh: true, settled: true)
    }

    func margin(_ round: LoginSyncRound, identity: String? = SyncMac.identity, unconfirmed: Bool = false) throws -> TimeInterval? {
        var account = AccountSnapshot(provider: .codex, home: mac.home, name: "codex", isDefault: true)
        account.loginIdentity = identity
        account.isCopyUnconfirmed = unconfirmed
        let auth = try #require(CodexAuth.read(home: mac.home, files: mac.machine.files))
        return round.prepare(account, auth: auth, mayWrite: true, environment: mac.machine.environment).margin
    }

    var lineagePath: String { LoginLineage(environment: mac.machine.environment).path }

    // MARK: The line of a login is not known

    /// The state folder takes no new file: there is no lineage yet, and none
    /// can be recorded.
    @Test func aLoginWhoseLineageCannotBeRecordedIsNotRenewedWhileAnotherMacHoldsIt() throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)
        try FileManager.default.createDirectory(atPath: mac.machine.state, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: mac.machine.state)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mac.machine.state) }

        #expect(try margin(round([holder(head: sha("r1"))])) == nil)
        // At another head of the Login Identity: whether this Mac is behind is not known.
        #expect(try margin(round([holder(head: sha("r0"))])) == nil)
        // No file shows the login, and it was never seen on another Mac.
        #expect(try margin(round([])) == CodexTokenRefresh.margin)
        #expect(try margin(round([holder(head: sha("r1"), identity: sha("someone else"))])) == CodexTokenRefresh.margin)
        #expect(!FileManager.default.fileExists(atPath: lineagePath))
    }

    /// A lineage that is there but does not read may say the login was seen on
    /// another Mac, maybe its source.
    @Test func aLineageThatDoesNotReadLeavesTheLoginToCodex() throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)
        try FileManager.default.createDirectory(atPath: lineagePath, withIntermediateDirectories: true)

        #expect(try margin(round([])) == nil)
    }

    /// With no Login Identity, the other Macs' files are matched by the token's fingerprint.
    @Test func aLoginOfNoKnownIdentityIsMatchedByItsToken() throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)

        #expect(try margin(round([holder(head: sha("r2"), lineage: [sha("r1")])]), identity: nil) == nil)
        #expect(try margin(round([holder(head: sha("r1"))]), identity: nil) == nil)
        #expect(try margin(round([holder(head: sha("r9"), lineage: [sha("r8")])]), identity: nil) == CodexTokenRefresh.margin)
        #expect(try margin(round([]), identity: nil) == CodexTokenRefresh.margin)
    }

    /// A login not known to be no copy is never recorded in the lineage, and
    /// not renewed while another Mac holds its Login Identity.
    @Test func aLoginNotKnownToBeNoCopyIsNotRenewedWhileAnotherMacHoldsIt() throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)

        #expect(try margin(round([holder(head: sha("r1"))]), unconfirmed: true) == nil)
        #expect(try margin(round([]), unconfirmed: true) == CodexTokenRefresh.margin)
        #expect(!FileManager.default.fileExists(atPath: lineagePath))
    }

    // MARK: A file not read

    /// A login once seen on another Mac, with that Mac's file not read now:
    /// the Mac may hold it still, as its source.
    @Test func aLoginOnceSharedIsNotRenewedWhileAFileIsNotRead() throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)
        let lineage = LoginLineage(environment: mac.machine.environment)

        // Never seen on another Mac: renewed as before, file read or not.
        #expect(try margin(round([], unread: ["1111111111111111"])) == CodexTokenRefresh.margin)
        lineage.noteShared(home: mac.home)
        #expect(lineage.wasShared(home: mac.home))
        #expect(try margin(round([], unread: ["1111111111111111"])) == nil)
        // Every file read and none holds it: this Mac's alone.
        #expect(try margin(round([])) == CodexTokenRefresh.margin)
    }

    // MARK: A consent that does not read

    @Test func aConsentThatDoesNotReadIsNotTakenForOff() {
        let first = "0000000000000000", second = "2222222222222222"
        let line = LoginLineage.Line(identity: identity, head: sha("r1"), lineage: [])
        let survey = LoginSyncPlan.survey(of: line, among: [holder("1111111111111111", head: sha("r1"))])
        let now = mac.machine.clock.now()
        func margin(_ me: String, _ consent: LoginSyncPlan.Consent) -> TimeInterval? {
            let early = LoginSyncPlan.Early(consent: consent, keyKept: true, settled: true, wasShared: true, now: now)
            return LoginSyncPlan.refreshMargin(survey, macID: me, early: early, expiresIn: 1.9 * 86_400)
        }
        #expect(margin(second, .off) == CodexTokenRefresh.margin)
        #expect(margin(second, .unknown) == nil)
        #expect(margin(first, .unknown) == CodexTokenRefresh.margin)
        #expect(margin(second, .on) == LoginSyncPlan.receiverMargin)
    }

    @Test func mergeTellsAConsentThatDoesNotReadFromNone() throws {
        let consent = LoginSyncConsent(environment: mac.machine.environment)
        let identity = SyncMac.identity
        #expect(consent.merge([], held: [identity], pressed: false) == ([:], false))
        try FileManager.default.createDirectory(atPath: consent.path, withIntermediateDirectories: true)
        let seen = LoginSyncConsentMark(on: true, at: mac.machine.clock.now().addingTimeInterval(-60))
        #expect(consent.merge([], held: [identity], pressed: true) == ([:], true))
        // A mark seen in a file decides its own login; the rest stay unknown.
        let merged = consent.merge([[identity: seen]], held: [identity, sha("another")], pressed: false)
        #expect(merged == ([identity: seen], true))
        #expect(LoginSyncPlan.Consent(merged.marks[identity], unread: merged.unread) == .on)
        #expect(LoginSyncPlan.Consent(merged.marks[sha("another")], unread: merged.unread) == .unknown)
    }

    /// The consent kept here does not read and Sync was never seen in a file:
    /// a receiver leaves the login to the source, as when Sync is on.
    @Test func aReceiverWithAConsentThatDoesNotReadLeavesTheLoginToTheSource() async throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)
        try mac.iCloudSync()
        try mac.putHolder(source, head: sha("r1"))
        mac.answerRefresh("r2")
        try FileManager.default.createDirectory(atPath: LoginSyncConsent(environment: mac.machine.environment).path, withIntermediateDirectories: true)

        await mac.round()

        #expect(mac.tokenRequests == 0)
        #expect(mac.storedRefresh == "r1")
    }

    // MARK: A Mac Login Sync does not touch

    /// Sync never pressed and the consent reading as none: copies renew as without Login Sync.
    @Test func aReceiverWithNoConsentRenewsAsWithoutLoginSync() async throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)
        try mac.iCloudSync()
        try mac.putHolder(source, head: sha("r1"))
        mac.answerRefresh("r2")

        await mac.round()

        #expect(mac.tokenRequests == 1)
        #expect(mac.storedRefresh == "r2")
    }

    /// Mac Totals off: Login Sync reads nothing, so nothing it cannot read holds the login back.
    @Test func withMacTotalsOffALoginIsRenewedAsBefore() async throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)
        try FileManager.default.createDirectory(atPath: lineagePath, withIntermediateDirectories: true)
        mac.answerRefresh("r2")

        await mac.round()

        #expect(mac.tokenRequests == 1)
        #expect(mac.storedRefresh == "r2")
    }

    /// Mac Totals on, and no other Mac's file ever seen.
    @Test func withNoOtherMacEverSeenALoginIsRenewedAsBefore() async throws {
        mac.login(refresh: "r1", daysLeft: minutesLeft / 1440)
        try mac.iCloudSync()
        mac.answerRefresh("r2")

        let snapshot = await mac.round()

        #expect(mac.standing(snapshot) == .alone)
        #expect(mac.tokenRequests == 1)
        #expect(mac.storedRefresh == "r2")
    }
}
