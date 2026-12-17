import Foundation

/// What the engine knows at one moment: everything the menu bar and panel
/// models are built from.
public struct Snapshot: Equatable, Sendable {
    public var accounts: [AccountSnapshot]
    public var isRefreshing: Bool
    public var lastRefreshAt: Date?
    /// Tokens by Account, date and model; nil until the first read of the logs ends.
    public var tokenLedger: TokenLedger?
    /// The first read of the logs is still running in the background.
    public var isReadingTokenLedger: Bool
    /// The prices costs are worked out with; nil when there is no table at all.
    public var priceTable: PriceTable?
    /// Where that table came from and how the latest download went.
    public var priceTableStatus: PriceTableStatus
    /// The first search for Accounts has not ended, so no Accounts does not
    /// yet mean none were found.
    public var isFindingAccounts: Bool
    /// Mac Totals as of its last pass; nil while the user has it off.
    public var macTotals: MacTotalsState?
    /// Login Sync (ADR 0006); nil while Mac Totals is off.
    public var loginSync: LoginSyncState?

    public init(accounts: [AccountSnapshot] = [], isRefreshing: Bool = false, lastRefreshAt: Date? = nil, tokenLedger: TokenLedger? = nil, isReadingTokenLedger: Bool = false, priceTable: PriceTable? = nil, priceTableStatus: PriceTableStatus = PriceTableStatus(), isFindingAccounts: Bool = false, macTotals: MacTotalsState? = nil, loginSync: LoginSyncState? = nil) {
        self.accounts = accounts
        self.isRefreshing = isRefreshing
        self.lastRefreshAt = lastRefreshAt
        self.tokenLedger = tokenLedger
        self.isReadingTokenLedger = isReadingTokenLedger
        self.priceTable = priceTable
        self.priceTableStatus = priceTableStatus
        self.isFindingAccounts = isFindingAccounts
        self.macTotals = macTotals
        self.loginSync = loginSync
    }
}

public struct AccountSnapshot: Equatable, Sendable, Identifiable {
    /// The home folder as written (not resolved), which also names the Account.
    public var id: String { home }
    public var provider: Provider
    public var home: String
    public var name: String
    public var isDefault: Bool
    /// The last reading we trust, as captured (not decayed).
    public var reading: UsageReading?
    /// What went wrong on the latest attempt, if anything.
    public var problem: AccountProblem?
    /// One capital letter on the logo, or nil for none.
    public var badge: String?
    /// Left out of the Menu-Bar Item and the Usage Panel by the user's choice.
    public var isHidden = false
    /// The login's email: Claude's from `.claude.json`, Codex's from its usage answer.
    public var email: String?
    /// The login's Login Identity (a SHA-256), which matches it with the same
    /// login on an Other Mac; nil when the login files do not say.
    public var loginIdentity: String?
    /// Holds the same login as another Account (equal refresh-token fingerprints).
    /// A copy's login is never refreshed: refreshing it would rotate the real one.
    public var isCopy = false
    /// Whether the last look could not tell if this Account is a copy: the
    /// record of copies could not be read, its own refresh token is unknown,
    /// or a login of its Provider could not be read. A removal treats such an
    /// Account as a copy and does not sign it out.
    public var isCopyUnconfirmed = false
    /// Reset Credits left: Codex's from its usage answer, Claude's from its
    /// grants. nil when the count is not known, and then no line is drawn.
    public var resetCredits: Int?
    /// The Reset Credit rows and the state of a claim.
    public var resetCreditList = ResetCreditList()
    /// Where this Codex login stands with the other Macs (Login Sync, ADR 0006);
    /// nil while Mac Totals is off or the login was not looked at.
    public var loginSync: LoginSyncStanding?
    /// When this Codex login's access token expires, as its last read left it;
    /// its Codex renews it `CodexTokenRefresh.codexMargin` before. nil when not known.
    public var accessExpiresAt: Date?

    /// Another Mac holds this login too, or did: signing it out here would end it there.
    public var isSharedWithOtherMacs: Bool {
        switch loginSync {
        case .shared, .behind, .split, .rewound: true
        case .alone, nil: false
        }
    }

    /// A reading older than this is a Stale Reading.
    public static let staleAfter: TimeInterval = 15 * 60

    public func isStale(at now: Date) -> Bool {
        guard let reading else { return false }
        return now.timeIntervalSince(reading.capturedAt) > Self.staleAfter
    }

    /// The state the warning lines are drawn from. An expired login shows at once,
    /// and so does a failed connection or an unreadable answer with no value yet;
    /// with a value they wait until it is stale, as one miss is not worth a warning.
    public func health(at now: Date) -> AccountHealth {
        if problem == .loginExpired { return .loginExpired }
        if reading != nil, !isStale(at: now) { return .normal }
        switch problem {
        case .connectionFailed: return .connectionFailed
        case .unreadableResponse: return .unreadableResponse
        case .loginExpired, nil: return reading == nil ? .loading : .stale
        }
    }

    public init(provider: Provider, home: String, name: String, isDefault: Bool, reading: UsageReading? = nil, problem: AccountProblem? = nil) {
        self.provider = provider
        self.home = home
        self.name = name
        self.isDefault = isDefault
        self.reading = reading
        self.problem = problem
    }
}

public enum AccountHealth: Equatable, Sendable {
    /// No reading yet and nothing has failed.
    case loading
    case normal
    case stale
    case loginExpired
    case connectionFailed
    case unreadableResponse
}

public enum AccountProblem: Equatable, Sendable {
    /// Expired token, or the usage endpoint answered 401.
    case loginExpired
    case connectionFailed
    /// The answer arrived but its shape is not one we can read.
    case unreadableResponse
}
