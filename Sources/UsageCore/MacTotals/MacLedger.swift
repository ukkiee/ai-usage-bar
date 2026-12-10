import CryptoKit
import Foundation

/// Whether a Mac is a laptop or a desktop, for the icon its row in settings gets.
public enum MacKind: String, Equatable, Sendable {
    case laptop, desktop
}

/// One Mac's Token Usage by day, Login Identity and model, as it goes to iCloud
/// Drive (Mac Ledger, ADR 0005). Only the Mac it names writes it. It holds no
/// credential, token, email, prompt or path: an Account is its Login Identity
/// hash, its Provider and the name it wears on that Mac.
public struct MacLedger: Equatable, Sendable {
    /// The format this version writes. A file of a higher one is not read.
    public static let format = 1

    public var macID: String
    public var macName: String
    /// nil from an app that did not write it yet.
    public var kind: MacKind?
    /// The app version that wrote it ("0.3.0"); nil from an app that did not write it yet.
    public var appVersion: String?
    public var writtenAt: Date
    /// The zone its days are in, that Mac's own.
    public var timeZone: String
    public var accounts: [MacLedgerAccount]

    public init(macID: String, macName: String, writtenAt: Date, timeZone: String, accounts: [MacLedgerAccount], kind: MacKind? = nil, appVersion: String? = nil) {
        self.macID = macID
        self.macName = macName
        self.kind = kind
        self.appVersion = appVersion
        self.writtenAt = writtenAt
        self.timeZone = timeZone
        self.accounts = accounts
    }

    /// This Mac's ledger: every Account, hidden ones too (another Mac may show
    /// the same login), with its rows in a fixed order so that two ledgers of
    /// the same counts compare equal.
    init(mac: MacTotalsMac, writtenAt: Date, timeZone: TimeZone, ledger: TokenLedger, accounts: [AccountSnapshot]) {
        var byAccount: [String: [MacLedgerRow]] = [:]
        for (key, counts) in ledger.rows where !counts.isZero {
            byAccount[key.account, default: []].append(MacLedgerRow(day: key.day, model: key.model, speed: key.speed, inferenceGeo: key.inferenceGeo, counts: counts))
        }
        self.init(
            macID: mac.id, macName: mac.name, writtenAt: writtenAt, timeZone: timeZone.identifier,
            accounts: accounts.map { account in
                MacLedgerAccount(
                    loginIdentity: account.loginIdentity, provider: account.provider, name: account.name, isHidden: account.isHidden,
                    rows: (byAccount[account.id] ?? []).sorted { $0.order.lexicographicallyPrecedes($1.order) }
                )
            },
            kind: mac.kind, appVersion: mac.appVersion
        )
    }

    /// The same counts and names, whenever they were written.
    func sameContents(as other: MacLedger) -> Bool {
        var other = other
        other.writtenAt = writtenAt
        return self == other
    }
}

public struct MacLedgerAccount: Equatable, Sendable {
    /// nil when that Mac could not read it: such an Account is never merged.
    public var loginIdentity: String?
    public var provider: Provider
    public var name: String
    public var isHidden: Bool
    public var rows: [MacLedgerRow]

    public init(loginIdentity: String?, provider: Provider, name: String, isHidden: Bool, rows: [MacLedgerRow]) {
        self.loginIdentity = loginIdentity
        self.provider = provider
        self.name = name
        self.isHidden = isHidden
        self.rows = rows
    }
}

public struct MacLedgerRow: Equatable, Sendable {
    public var day: LedgerDay
    public var model: String
    public var speed: String?
    public var inferenceGeo: String?
    public var counts: TokenCounts

    public init(day: LedgerDay, model: String, speed: String? = nil, inferenceGeo: String? = nil, counts: TokenCounts) {
        self.day = day
        self.model = model
        self.speed = speed
        self.inferenceGeo = inferenceGeo
        self.counts = counts
    }

    fileprivate var order: [String] { [day.description, model, speed ?? "", inferenceGeo ?? ""] }
}

/// This Mac as its Mac Ledger names it.
public struct MacTotalsMac: Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: MacKind?
    public var appVersion: String?

    public init(id: String, name: String, kind: MacKind? = nil, appVersion: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.appVersion = appVersion
    }

    /// The id is 16 hex digits of SHA-256 over the hardware UUID: the same after
    /// a reinstall or a wiped state folder, and the UUID never leaves the Mac.
    /// nil when the UUID cannot be read, since any other id could change and
    /// leave a second file counting the same logs.
    static func this(_ environment: Environment) -> MacTotalsMac? {
        guard let uuid = environment.thisMac.hardwareUUID(), !uuid.isEmpty else { return nil }
        let hash = SHA256.hash(data: Data(("ai-usage-bar mac id 1\n" + uuid).utf8)).map { String(format: "%02x", $0) }.joined()
        let name = environment.thisMac.computerName()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let version = environment.thisMac.appVersion()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return MacTotalsMac(
            id: String(hash.prefix(16)), name: String((name.isEmpty ? "Mac" : name).prefix(MacLedgerCoding.longestText)),
            kind: environment.thisMac.kind(), appVersion: version.isEmpty ? nil : String(version.prefix(MacLedgerCoding.longestText))
        )
    }
}

/// How a Mac Ledger is written and read. A file is read whole or not at all:
/// one value out of bounds means the file was not written by this app as it
/// should be, so none of it is trusted.
enum MacLedgerCoding {
    static let longestText = 200
    static let mostAccounts = 200
    static let mostRows = 50_000

    enum Read: Equatable {
        case ledger(MacLedger)
        /// A higher format than this version knows: the other Mac runs a newer app.
        case newerFormat
        case unreadable(String)
    }

    static func isMacID(_ text: some StringProtocol) -> Bool {
        text.count == 16 && text.allSatisfy(isLowerHex)
    }

    static func encode(_ ledger: MacLedger) throws -> Data {
        let file = File(
            format: MacLedger.format, mac: .init(id: ledger.macID, name: ledger.macName, kind: ledger.kind?.rawValue, app: ledger.appVersion),
            writtenAt: ledger.writtenAt.timeIntervalSince1970.rounded(.down), timeZone: ledger.timeZone,
            accounts: ledger.accounts.map { account in
                File.Account(
                    loginIdentity: account.loginIdentity, provider: account.provider.rawValue, name: account.name, hidden: account.isHidden,
                    rows: account.rows.map { row in
                        File.Row(
                            day: row.day.description, model: row.model, speed: row.speed, geo: row.inferenceGeo,
                            input: row.counts.input, output: row.counts.output, cacheRead: row.counts.cacheRead,
                            cacheWrite5m: row.counts.cacheWrite5m, cacheWrite1h: row.counts.cacheWrite1h, tokens: row.counts.tokenUsage
                        )
                    }
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    static func decode(_ data: Data) -> Read {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return .unreadable("not a Mac Ledger") }
        if header.format > MacLedger.format { return .newerFormat }
        guard header.format == MacLedger.format else { return .unreadable("format \(header.format)") }
        let file: File
        do {
            file = try decoder.decode(File.self, from: data)
        } catch {
            return .unreadable("does not decode")
        }
        guard isMacID(file.mac.id) else { return .unreadable("mac id") }
        guard file.writtenAt.isFinite, abs(file.writtenAt) < 1e11 else { return .unreadable("writtenAt") }
        guard file.accounts.count <= mostAccounts else { return .unreadable("too many accounts") }
        guard [file.mac.name, file.timeZone, file.mac.app ?? ""].allSatisfy(isShortText) else { return .unreadable("text too long") }
        var accounts: [MacLedgerAccount] = []
        for account in file.accounts {
            guard let provider = Provider(rawValue: account.provider) else { return .unreadable("provider") }
            guard account.loginIdentity.map(isIdentity) ?? true else { return .unreadable("login identity") }
            guard isShortText(account.name), account.rows.count <= mostRows else { return .unreadable("account") }
            var rows: [MacLedgerRow] = []
            for row in account.rows {
                guard let day = day(row.day) else { return .unreadable("day") }
                guard [row.model, row.speed ?? "", row.geo ?? ""].allSatisfy(isShortText), !row.model.isEmpty else { return .unreadable("model") }
                let counts = [row.input, row.output, row.cacheRead, row.cacheWrite5m, row.cacheWrite1h, row.tokens]
                guard counts.allSatisfy({ $0 >= 0 }) else { return .unreadable("negative count") }
                rows.append(MacLedgerRow(
                    day: day, model: row.model, speed: row.speed, inferenceGeo: row.geo,
                    counts: TokenCounts(input: row.input, output: row.output, cacheRead: row.cacheRead, cacheWrite5m: row.cacheWrite5m, cacheWrite1h: row.cacheWrite1h, tokenUsage: row.tokens)
                ))
            }
            accounts.append(MacLedgerAccount(loginIdentity: account.loginIdentity, provider: provider, name: account.name, isHidden: account.hidden, rows: rows))
        }
        // A kind this version does not know only costs the icon, not the file.
        let kind = file.mac.kind.flatMap(MacKind.init(rawValue:))
        return .ledger(MacLedger(
            macID: file.mac.id, macName: file.mac.name, writtenAt: Date(timeIntervalSince1970: file.writtenAt), timeZone: file.timeZone,
            accounts: accounts, kind: kind, appVersion: file.mac.app
        ))
    }

    private static func isShortText(_ text: String) -> Bool { text.count <= longestText }

    private static func isIdentity(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy(isLowerHex)
    }

    /// 0-9 and a-f only: `isHexDigit` also takes fullwidth forms and capitals.
    private static func isLowerHex(_ character: Character) -> Bool {
        character.isASCII && (character.isNumber || ("a"..."f").contains(character))
    }

    /// "2026-12-09", a date that exists.
    static func day(_ text: String) -> LedgerDay? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let date = Int(parts[2]) else { return nil }
        let day = LedgerDay(year: year, month: month, day: date)
        // Through the calendar and back: "02-30" comes back as another date.
        guard (1...12).contains(month), (1...31).contains(date), day.adding(days: 0) == day else { return nil }
        return day
    }

    private struct Header: Decodable {
        var format: Int
    }

    private struct File: Codable {
        var format: Int
        var mac: Mac
        var writtenAt: Double
        var timeZone: String
        var accounts: [Account]

        /// `kind` and `app` are left out by older apps, which also skip them when reading.
        struct Mac: Codable {
            var id: String
            var name: String
            var kind: String?
            var app: String?
        }

        struct Account: Codable {
            var loginIdentity: String?
            var provider: String
            var name: String
            var hidden: Bool
            var rows: [Row]
        }

        struct Row: Codable {
            var day: String
            var model: String
            var speed: String?
            var geo: String?
            var input: Int
            var output: Int
            var cacheRead: Int
            var cacheWrite5m: Int
            var cacheWrite1h: Int
            var tokens: Int
        }
    }
}
