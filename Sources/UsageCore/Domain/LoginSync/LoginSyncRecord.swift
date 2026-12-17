import CryptoKit
import Foundation

/// One Mac's Login Sync file in iCloud Drive, `AI Usage Bar/codex-logins/<mac id>.json`,
/// written by that Mac alone (ADR 0006, ADR 0011). It names the Codex logins the
/// Mac holds by refresh-token fingerprints, the consent to Sync as this Mac
/// last knew it, and, only while another Mac is behind on a login, that login
/// sealed with the key of the token the Mac behind holds.
struct LoginSyncRecord: Equatable, Sendable {
    static let format = 1
    /// The `loginChain` this app writes: it seals with token keys.
    static let chain = 1

    var macID: String
    var macName: String
    var writtenAt: Date
    /// The token-keyed Login Sync this Mac knows; nil for an app from before
    /// ADR 0011, which can neither open a login sealed this way nor hand one over.
    var loginChain: Int?
    /// The consent to Sync as this Mac last knew it; nil when it never knew one.
    /// Not signed: what a forged one can and cannot do is in ADR 0011.
    var consent: LoginSyncConsentMark?
    /// "Sync" was pressed on this Mac and is on.
    var pressed: Bool = false
    var logins: [LoginSyncEntry]

    var knowsChain: Bool { (loginChain ?? 0) >= Self.chain }

    /// This file as a Mac whose clock reads `now` takes it, before anything
    /// reads it: a consent mark ahead of that clock (`LoginSyncConsentMark.isAhead`)
    /// is dropped, and "pressed" stands only with a mark that is on.
    func taken(at now: Date) -> LoginSyncRecord {
        var record = self
        if record.consent?.isAhead(of: now) == true { record.consent = nil }
        record.pressed = record.pressed && record.consent?.on == true
        return record
    }
}

/// The consent to Sync, with when it was given or taken back. Every Mac keeps
/// the latest it has seen, its own or in another Mac's file: the latest wins,
/// so it outlives the Mac it was given on, and taking it back on any Mac
/// reaches them all.
public struct LoginSyncConsentMark: Codable, Equatable, Sendable {
    public var on: Bool
    public var at: Date

    public init(on: Bool, at: Date) {
        self.on = on
        self.at = at
    }

    /// Dated further ahead of `now` than a Mac's clock is let be off
    /// (`LoginSyncPlan.clockSkew`). Such a mark is neither taken nor kept: the
    /// latest wins, so one dated years ahead would win over every press until then.
    func isAhead(of now: Date) -> Bool {
        at.timeIntervalSince(now) > LoginSyncPlan.clockSkew
    }

    /// The latest of `marks` not ahead of `now`; a tie goes to off, the safer side.
    static func latest(_ marks: [LoginSyncConsentMark?], now: Date) -> LoginSyncConsentMark? {
        let all = marks.compactMap { $0 }.filter { !$0.isAhead(of: now) }
        guard let at = all.map(\.at).max() else { return nil }
        return LoginSyncConsentMark(on: all.filter { $0.at == at }.allSatisfy(\.on), at: at)
    }

    /// A press at `now`, dated after `latest`, the latest mark seen, when that
    /// one is ahead of this Mac's clock by no more than `isAhead` lets in:
    /// a press on a Mac whose clock is a little behind still wins. Files carry
    /// whole seconds, so it is dated at least a whole second after.
    static func press(_ on: Bool, now: Date, after latest: LoginSyncConsentMark?) -> LoginSyncConsentMark {
        guard let latest, !latest.isAhead(of: now) else { return LoginSyncConsentMark(on: on, at: now) }
        let after = Date(timeIntervalSince1970: latest.at.timeIntervalSince1970.rounded(.down) + 1)
        return LoginSyncConsentMark(on: on, at: max(now, after))
    }
}

/// One Codex login on one Mac.
struct LoginSyncEntry: Equatable, Sendable {
    /// Its Login Identity (ADR 0005).
    var identity: String
    /// This Mac is not first in mac id order among the Macs holding a login of
    /// this Login Identity (`LoginSyncPlan.rank`): it renews only in its turn.
    var receives: Bool
    /// The SHA-256 of the refresh token it holds now.
    var head: String
    /// The fingerprints it held before, oldest first (`LoginLineage`).
    var lineage: [String]
    var accessExpiresAt: Date?
    /// The login sealed for each Mac behind on it, one per fingerprint those
    /// Macs hold (`LoginSeal`).
    var sealed: [SealedFor] = []
}

/// The login sealed with the key of `from`, a fingerprint a Mac behind holds.
struct SealedFor: Codable, Equatable, Sendable {
    var from: String
    var login: String
}

/// How a Login Sync file is written and read. A file is read whole or not at
/// all: one value out of bounds means it was not written by this app as it should be.
enum LoginSyncCoding {
    /// Also the most sealed logins an entry carries and the most keys a login
    /// keeps (`LoginKeyRing`): one per fingerprint of its lineage.
    static let longestLineage = 20
    static let mostLogins = 200
    static let longestText = 200
    static let longestSealed = 64 * 1024

    enum Read: Equatable {
        case record(LoginSyncRecord)
        case newerFormat
        case unreadable(String)
    }

    static func encode(_ record: LoginSyncRecord) throws -> Data {
        let file = File(
            format: LoginSyncRecord.format, macID: record.macID, macName: record.macName,
            writtenAt: record.writtenAt.timeIntervalSince1970.rounded(.down), keyCheck: nil,
            loginChain: record.loginChain, syncOn: record.consent?.on, syncAt: record.consent.map { $0.at.timeIntervalSince1970.rounded(.down) },
            syncPressed: record.pressed ? true : nil,
            logins: record.logins.map {
                File.Login(identity: $0.identity, receives: $0.receives, head: $0.head, lineage: $0.lineage,
                           accessExpiresAt: $0.accessExpiresAt.map { $0.timeIntervalSince1970.rounded(.down) }, sealed: nil,
                           sealedLogins: $0.sealed.isEmpty ? nil : $0.sealed)
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    /// A file from an app before ADR 0011 reads too: its key check and a
    /// login sealed with a pasted key are checked for bounds and set aside,
    /// since no key here opens them.
    static func decode(_ data: Data) -> Read {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return .unreadable("not a Login Sync file") }
        if header.format > LoginSyncRecord.format { return .newerFormat }
        guard header.format == LoginSyncRecord.format else { return .unreadable("format \(header.format)") }
        guard let file = try? decoder.decode(File.self, from: data) else { return .unreadable("does not decode") }
        guard MacLedgerCoding.isMacID(file.macID) else { return .unreadable("mac id") }
        guard file.macName.count <= longestText else { return .unreadable("mac name") }
        guard file.writtenAt.isFinite, abs(file.writtenAt) < 1e11 else { return .unreadable("writtenAt") }
        if let check = file.keyCheck { guard check.count == 16, check.allSatisfy(isLowerHex) else { return .unreadable("key check") } }
        if let chain = file.loginChain { guard chain >= 1 else { return .unreadable("login chain") } }
        guard (file.syncOn == nil) == (file.syncAt == nil) else { return .unreadable("consent") }
        if let at = file.syncAt { guard at.isFinite, abs(at) < 1e11 else { return .unreadable("consent") } }
        guard file.logins.count <= mostLogins else { return .unreadable("too many logins") }
        var logins: [LoginSyncEntry] = []
        for login in file.logins {
            guard isFingerprint(login.identity), isFingerprint(login.head) else { return .unreadable("fingerprint") }
            guard login.lineage.count <= longestLineage, login.lineage.allSatisfy(isFingerprint) else { return .unreadable("lineage") }
            let sealed = login.sealedLogins ?? []
            guard (login.sealed?.count ?? 0) <= longestSealed, sealed.count <= longestLineage,
                  sealed.allSatisfy({ isFingerprint($0.from) && $0.login.count <= longestSealed }) else { return .unreadable("sealed login") }
            if let expiry = login.accessExpiresAt { guard expiry.isFinite, abs(expiry) < 1e11 else { return .unreadable("expiry") } }
            logins.append(LoginSyncEntry(
                identity: login.identity, receives: login.receives, head: login.head, lineage: login.lineage,
                accessExpiresAt: login.accessExpiresAt.map(Date.init(timeIntervalSince1970:)), sealed: sealed
            ))
        }
        var consent: LoginSyncConsentMark?
        if let on = file.syncOn, let at = file.syncAt { consent = LoginSyncConsentMark(on: on, at: Date(timeIntervalSince1970: at)) }
        return .record(LoginSyncRecord(macID: file.macID, macName: file.macName, writtenAt: Date(timeIntervalSince1970: file.writtenAt),
                                       loginChain: file.loginChain, consent: consent, pressed: file.syncPressed ?? false, logins: logins))
    }

    static func isFingerprint(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy(isLowerHex)
    }

    private static func isLowerHex(_ character: Character) -> Bool {
        ("0"..."9").contains(character) || ("a"..."f").contains(character)
    }

    private struct Header: Decodable {
        var format: Int
    }

    /// New fields are optional and left out when empty: an app from before
    /// reads the file with the fields it knows and ignores the rest.
    private struct File: Codable {
        var format: Int
        var macID: String
        var macName: String
        var writtenAt: Double
        var keyCheck: String?
        var loginChain: Int?
        var syncOn: Bool?
        var syncAt: Double?
        var syncPressed: Bool?
        var logins: [Login]

        struct Login: Codable {
            var identity: String
            var receives: Bool
            var head: String
            var lineage: [String]
            var accessExpiresAt: Double?
            var sealed: String?
            var sealedLogins: [SealedFor]?
        }
    }
}

/// A Codex login as it travels between Macs: the token fields of `auth.json`
/// and its `last_refresh`, nothing else.
struct SealedLogin: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var idToken: String
    var accountID: String?
    var lastRefresh: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case idToken = "id_token"
        case accountID = "account_id"
        case lastRefresh = "last_refresh"
    }

    /// From `CodexAuthFile.tokens`; nil without the three tokens Codex needs.
    init?(tokens: [String: String]) {
        guard let access = tokens["access_token"], !access.isEmpty,
              let refresh = tokens["refresh_token"], !refresh.isEmpty,
              let id = tokens["id_token"], !id.isEmpty else { return nil }
        accessToken = access
        refreshToken = refresh
        idToken = id
        accountID = tokens["account_id"]
        lastRefresh = tokens["last_refresh"]
    }

    /// The fields `CodexAuthFile.replace` sets.
    var tokenFields: [String: String] {
        var fields = ["access_token": accessToken, "refresh_token": refreshToken, "id_token": idToken]
        if let accountID { fields["account_id"] = accountID }
        return fields
    }
}

/// The key a refresh token gives (ADR 0011): every Mac holding that token
/// derives the same one, and only from the token. The Login Identity is bound
/// in, so the key of one token is not the key of another login's.
struct LoginTokenKey: Equatable, Sendable {
    static let byteCount = 32

    let bytes: Data

    init(refreshToken: String, identity: String) {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(refreshToken.utf8)),
            salt: Data("ai-usage-bar codex login sync token key".utf8),
            info: Data(("1\n" + identity).utf8),
            outputByteCount: Self.byteCount
        )
        bytes = key.withUnsafeBytes { Data($0) }
    }

    init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    var symmetric: SymmetricKey { SymmetricKey(data: bytes) }
}

/// AES-GCM with the key of the token a Mac behind holds. The Mac sealing it,
/// the login, the fingerprint it is sealed for (`from`) and the one it leads to
/// (`to`) are bound in as associated data, so a sealed login copied into
/// another entry, another Mac's file or under another fingerprint does not open.
enum LoginSeal {
    static func seal(_ login: SealedLogin, key: LoginTokenKey, macID: String, identity: String, to: String, from: String) throws -> String {
        let data = try JSONEncoder().encode(login)
        let box = try AES.GCM.seal(data, using: key.symmetric, authenticating: associatedData(macID: macID, identity: identity, to: to, from: from))
        guard let combined = box.combined else { throw CryptoKitError.incorrectParameterSize }
        return combined.base64EncodedString()
    }

    /// nil when it does not open with `key` (another token's, or not sealed for
    /// this entry), or opens to a login whose refresh token is not `to`'s.
    static func open(_ sealed: String, key: LoginTokenKey, macID: String, identity: String, to: String, from: String) -> SealedLogin? {
        guard let combined = Data(base64Encoded: sealed),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let data = try? AES.GCM.open(box, using: key.symmetric, authenticating: associatedData(macID: macID, identity: identity, to: to, from: from)),
              let login = try? JSONDecoder().decode(SealedLogin.self, from: data),
              LoginCopies.fingerprint(login.refreshToken) == to else { return nil }
        return login
    }

    private static func associatedData(macID: String, identity: String, to: String, from: String) -> Data {
        Data(("ai-usage-bar codex login 2\n" + macID + "\n" + identity + "\n" + to + "\n" + from).utf8)
    }
}
