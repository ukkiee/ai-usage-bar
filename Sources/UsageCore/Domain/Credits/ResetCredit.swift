import Foundation

/// Which limits a Reset Credit fills, in the order rows with the same expiry
/// are listed.
public enum ResetCreditKind: Int, Comparable, Sendable {
    case session
    case weekly
    case fable
    case full

    public static func < (lhs: ResetCreditKind, rhs: ResetCreditKind) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One row of an Account's Reset Credits: a Codex credit, or a Claude grant,
/// which may hold several resets under one id.
public struct ResetCreditItem: Equatable, Sendable, Identifiable {
    /// The credit or grant id a claim names.
    public var id: String
    public var kind: ResetCreditKind
    /// Resets left under this id; a Codex credit is one.
    public var count: Int
    /// nil when it does not expire.
    public var expiresAt: Date?
    /// Whether it may be used now. A listed Codex credit always may; a Claude
    /// grant only when it says `usable_now` and is not `paused`.
    public var isUsable: Bool
    /// The Windows a claim fills as Claude names them (`clears`); nil for
    /// Codex, whose credits fill every limit.
    public var clears: [String]?

    public init(id: String, kind: ResetCreditKind, count: Int = 1, expiresAt: Date?, isUsable: Bool = true, clears: [String]? = nil) {
        self.id = id
        self.kind = kind
        self.count = count
        self.expiresAt = expiresAt
        self.isUsable = isUsable
        self.clears = clears
    }

    /// Soonest expiry first and none last, then by kind, then by id.
    static func sorted(_ items: [ResetCreditItem]) -> [ResetCreditItem] {
        items.sorted { a, b in
            switch (a.expiresAt, b.expiresAt) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return (a.kind, a.id) < (b.kind, b.id)
            }
        }
    }
}

extension Array where Element == ResetCreditItem {
    /// The resets these rows hold together; Int.max once the sum overflows.
    var resetCount: Int {
        reduce(0) { total, item in total.addingReportingOverflow(item.count).overflow ? Int.max : total + item.count }
    }
}

/// What came of the latest claim on an Account.
public enum ResetClaimOutcome: Equatable, Sendable {
    /// Reset, or the same request was already reset.
    case claimed
    case nothingToReset
    case noLongerAvailable
    /// Claude wants another grant used first; nothing was used.
    case otherFirst
    case notNow
    /// No answer that says what happened. The request id stays, so the next
    /// press sends the same claim and cannot spend a second credit.
    case unknown
    /// 401: the Account shows an expired login.
    case loginExpired
    /// 403: this login may not use Reset Credits.
    case forbidden
    /// Nothing was sent: the request id could not be saved first, or what a
    /// claim needs (a login, the organization, a well-formed id) is missing,
    /// or the login is not the one the claim was confirmed for. A profile that
    /// cannot be read (401 and 403 included) is one of these.
    case notSent
    /// "Check Again" of a request id no longer on disk: another folder or run got
    /// its result, or it was dropped at 30 days. Nothing was sent.
    case alreadySettled
    /// A "Use" of an owner with a claim of this run whose result is not known
    /// yet, or one still followed by its reads when it was pressed. Nothing
    /// was sent and no request id was taken.
    case pending

    /// Whether the claim has a known result, so its request id is dropped.
    /// Anything else keeps it, and a later press sends the same one again.
    var settles: Bool {
        switch self {
        case .claimed, .nothingToReset, .noLongerAvailable, .otherFirst, .notNow, .alreadySettled: true
        case .unknown, .loginExpired, .forbidden, .notSent, .pending: false
        }
    }
}

/// An Account's Reset Credit rows and its claim, as the panel draws them.
/// Never saved: after a restart a Codex list and Claude's grants are read
/// again at the first refresh.
public struct ResetCreditList: Equatable, Sendable {
    /// nil until read: a Codex list until its first read that works (a
    /// refresh's or the line's), Claude's grants until their first read.
    /// Claude's are also nil while unknown. A Codex list stays when a later
    /// read of it fails.
    public var items: [ResetCreditItem]?
    /// A read of Codex's list that opening the line (or a claim) started is
    /// out. A refresh's read leaves it off.
    public var isLoading = false
    /// The latest read of Codex's list that opening the line (or a claim)
    /// started failed, and no read has worked since. `items` keeps the list
    /// from before for the chip's step; the popover shows the failure, not
    /// its rows.
    public var loadFailed = false
    /// The credit whose claim is out or waiting to go; every "Use" of the
    /// Account is off meanwhile.
    public var claimingID: String?
    /// A claim that went out has its result shown while the reads after it
    /// (usage, Claude's grants) are still out; every "Use" stays off until they end.
    public var isReadingAfterClaim = false
    /// The credit of a claim this run sent with no known result yet, for the
    /// owner of the Account's login now. It can be checked again ("Check Again")
    /// under its own request id whatever the list and the count say now, and
    /// no other credit of that owner is claimed until its result is known. The
    /// engine keeps it by owner, apart from the Accounts, so a login file that
    /// cannot be read for a while loses none. Kept for the run only: after a
    /// restart the id waits on disk for a press of the same credit's row.
    public var unconfirmed: ResetCreditItem?
    /// The request id "Check Again" sends for `unconfirmed`.
    public var unconfirmedRequestID: String?
    /// The sha256 fingerprint of who owns the Account's login (Claude's
    /// organization, Codex's account); nil while Claude's is not read yet, or
    /// is being read again after its token changed.
    public var owner: String?
    /// The sha256 fingerprint of the login itself, which a claim confirmed
    /// before `owner` was known is tied to instead.
    public var login: String?
    public var outcome: ResetClaimOutcome?
    public var outcomeAt: Date?

    public init(items: [ResetCreditItem]? = nil) {
        self.items = items
    }
}

/// The claim the user confirmed, fixed when the dialog opens: it goes out
/// only to this owner and credit, and "Check Again" only under this request id.
public struct ResetClaimTarget: Equatable, Sendable {
    /// The Account whose line asked.
    public var account: String
    public var service: Provider
    /// `ResetCreditList.owner` as the line showed it.
    public var owner: String?
    /// `ResetCreditList.login`, for a claim confirmed before the owner was known.
    public var login: String?
    public var credit: String
    /// Set for "Check Again"; a "Use" has none, and only it may take a new id.
    public var requestID: String?

    public init(account: String, service: Provider, owner: String?, login: String?, credit: String, requestID: String?) {
        self.account = account
        self.service = service
        self.owner = owner
        self.login = login
        self.credit = credit
        self.requestID = requestID
    }
}

/// What both Providers' claims share.
enum ResetClaimRules {
    /// Time the claim request may take. The reads around it (the
    /// profile, the grants, the list) each keep the 15 s every read has.
    static let timeout: Double = 25
    /// A Codex list read within this is used again rather than asked for.
    static let listKeptFor: TimeInterval = 15 * 60
    /// Claude's grants are asked for at most this often per Account.
    static let grantInterval: TimeInterval = 60 * 60
    /// Codex's list is read again with no line opened this long after its
    /// last whole read.
    static let listReadInterval: TimeInterval = 60 * 60
    /// The least time between two asks for one Codex list with no line
    /// opened, and how soon one that failed or disagrees with the count is
    /// asked for again.
    static let listRetryInterval: TimeInterval = 15 * 60

    /// What the status says on its own; nil for a 2xx, whose body says. Any
    /// status other than 401 and 403 (429, 5xx, an unexpected 4xx) leaves
    /// open whether the claim landed.
    static func outcome(status: Int) -> ResetClaimOutcome? {
        switch status {
        case 200..<300: nil
        case 401: .loginExpired
        case 403: .forbidden
        default: .unknown
        }
    }

    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// A JSON true or false; a number is not one.
    static func flag(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// Every character from `allowed`, between 1 and `limit` of them.
    static func isToken(_ text: String, limit: Int, allowed: (Unicode.Scalar) -> Bool) -> Bool {
        (1...limit).contains(text.unicodeScalars.count) && text.unicodeScalars.allSatisfy(allowed)
    }
}
