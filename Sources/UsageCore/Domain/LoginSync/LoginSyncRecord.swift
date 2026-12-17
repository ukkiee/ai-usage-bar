import CryptoKit
import Foundation

/// One Mac's Login Sync file in iCloud Drive, `AI Usage Bar/codex-logins/<mac id>.json`,
/// written by that Mac alone (ADR 0006). It names the Codex logins the Mac holds by
/// refresh-token fingerprints, and carries a login, sealed, only while another
/// Mac is behind on it. A Mac that may not use a key ("Share Codex login" off,
/// or no key) writes the fingerprints alone, so the other Macs still see which
/// logins it holds.
struct LoginSyncRecord: Equatable, Sendable {
    static let format = 1

    var macID: String
    var macName: String
    var writtenAt: Date
    /// `LoginSyncKey.check` of the key this Mac seals with; nil when it uses
    /// none. Left out of the file then: an app that requires it reads no such
    /// file, and takes that Mac for one without Login Sync.
    var keyCheck: String?
    var logins: [LoginSyncEntry]
}

/// One Codex login on one Mac.
struct LoginSyncEntry: Equatable, Sendable {
    /// Its Login Identity (ADR 0005).
    var identity: String
    /// The user turned on "Receive login from other Macs" for it on that Mac.
    var receives: Bool
    /// The SHA-256 of the refresh token it holds now.
    var head: String
    /// The fingerprints it held before, oldest first (`LoginLineage`).
    var lineage: [String]
    var accessExpiresAt: Date?
    /// The login itself, sealed with the Login Sync key (`LoginSeal`).
    var sealed: String?
}

/// How a Login Sync file is written and read. A file is read whole or not at
/// all: one value out of bounds means it was not written by this app as it should be.
enum LoginSyncCoding {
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
            writtenAt: record.writtenAt.timeIntervalSince1970.rounded(.down), keyCheck: record.keyCheck,
            logins: record.logins.map {
                File.Login(identity: $0.identity, receives: $0.receives, head: $0.head, lineage: $0.lineage,
                           accessExpiresAt: $0.accessExpiresAt.map { $0.timeIntervalSince1970.rounded(.down) }, sealed: $0.sealed)
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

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
        guard file.logins.count <= mostLogins else { return .unreadable("too many logins") }
        var logins: [LoginSyncEntry] = []
        for login in file.logins {
            guard isFingerprint(login.identity), isFingerprint(login.head) else { return .unreadable("fingerprint") }
            guard login.lineage.count <= longestLineage, login.lineage.allSatisfy(isFingerprint) else { return .unreadable("lineage") }
            guard (login.sealed?.count ?? 0) <= longestSealed else { return .unreadable("sealed login") }
            if let expiry = login.accessExpiresAt { guard expiry.isFinite, abs(expiry) < 1e11 else { return .unreadable("expiry") } }
            logins.append(LoginSyncEntry(
                identity: login.identity, receives: login.receives, head: login.head, lineage: login.lineage,
                accessExpiresAt: login.accessExpiresAt.map(Date.init(timeIntervalSince1970:)), sealed: login.sealed
            ))
        }
        return .record(LoginSyncRecord(macID: file.macID, macName: file.macName, writtenAt: Date(timeIntervalSince1970: file.writtenAt), keyCheck: file.keyCheck, logins: logins))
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

    private struct File: Codable {
        var format: Int
        var macID: String
        var macName: String
        var writtenAt: Double
        var keyCheck: String?
        var logins: [Login]

        struct Login: Codable {
            var identity: String
            var receives: Bool
            var head: String
            var lineage: [String]
            var accessExpiresAt: Double?
            var sealed: String?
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

/// AES-GCM with the Login Sync key. The Mac, the login and the fingerprint the
/// login is sealed under are bound in as associated data, so a sealed login
/// copied into another entry or another Mac's file does not open.
enum LoginSeal {
    static func seal(_ login: SealedLogin, key: LoginSyncKey, macID: String, identity: String, head: String) throws -> String {
        let data = try JSONEncoder().encode(login)
        let box = try AES.GCM.seal(data, using: key.symmetric, authenticating: associatedData(macID: macID, identity: identity, head: head))
        guard let combined = box.combined else { throw CryptoKitError.incorrectParameterSize }
        return combined.base64EncodedString()
    }

    /// nil when it does not open with `key` (another key, or not sealed for this
    /// entry), or opens to a login whose refresh token is not `head`'s.
    static func open(_ sealed: String, key: LoginSyncKey, macID: String, identity: String, head: String) -> SealedLogin? {
        guard let combined = Data(base64Encoded: sealed),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let data = try? AES.GCM.open(box, using: key.symmetric, authenticating: associatedData(macID: macID, identity: identity, head: head)),
              let login = try? JSONDecoder().decode(SealedLogin.self, from: data),
              LoginCopies.fingerprint(login.refreshToken) == head else { return nil }
        return login
    }

    private static func associatedData(macID: String, identity: String, head: String) -> Data {
        Data(("ai-usage-bar codex login 1\n" + macID + "\n" + identity + "\n" + head).utf8)
    }
}
