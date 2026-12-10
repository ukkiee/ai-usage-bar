import Foundation

/// What the Usage Panel shows: the Account blocks, the token table and the
/// Usage Chart under them, and the footer, filtered by the user's display
/// choices. The app draws it and computes nothing: every string, colour step
/// and order is decided here.
public struct PanelModel: Equatable, Sendable {
    /// One block per Account that is not hidden, in the user's order.
    public var accounts: [PanelAccount]
    /// Shown instead of the blocks when there is none.
    public var emptyMessage: String?
    /// "설정 열기", a button under `emptyMessage`.
    public var emptyAction: String?
    public var footer: PanelFooter
    /// Tokens and API-Equivalent Cost by shown Account; nil until the first
    /// read of the logs ends, or with no Account shown.
    public var tokenTable: PanelTokenTable?
    /// "토큰 기록을 읽는 중…" where the table and chart go, while the first read
    /// of the logs runs (before it, too: the ledger is not there yet).
    public var tokenReadingText: String?
    /// The last 30 dates' totals over the shown Accounts; nil when the table is.
    public var usageChart: PanelUsageChart?
    /// Under the table and chart while Mac Totals is on and either is shown.
    public var macTotalsLine: PanelMacTotalsLine?

    /// `chartUnit` is the user's last pick of the chart's two units (`AppSettings.chartUnit`),
    /// `display` the items the user left on (`AppSettings.display`), the same for every Account.
    /// `offModelLimits` holds, by Account id, the Model-Scoped Windows switched
    /// off on that Account's screen (`AppSettings.offModelLimits`); the menu bar
    /// shows the Weekly Window and does not read it.
    /// `homeDirectory` writes a folder under it as "~/…" where two Accounts
    /// share a name and VoiceOver has to tell them apart.
    public init(snapshot: Snapshot, now: Date, timeZone: TimeZone, chartUnit: ChartUnit = .cost, display: PanelDisplay = PanelDisplay(), offModelLimits: [String: Set<String>] = [:], homeDirectory: String = "") {
        // The one place the shown Accounts are picked: the blocks, the table
        // and the chart all draw from this list.
        let shown = snapshot.accounts.filter { !$0.isHidden }
        let spoken = AccountSpokenName.names(snapshot.accounts, homeDirectory: homeDirectory)
        accounts = shown.map { PanelAccount(account: $0, spokenName: spoken[$0.id] ?? $0.name, now: now, timeZone: timeZone, display: display, offModelLimits: offModelLimits[$0.id] ?? []) }
        if !shown.isEmpty, display.tokenTable || display.chart {
            if let local = snapshot.tokenLedger {
                let (ledger, rows) = MacTotalsSum.combine(local, shown: shown, all: snapshot.accounts, macTotals: snapshot.macTotals)
                if display.tokenTable {
                    tokenTable = PanelTokenTable(ledger: ledger, prices: snapshot.priceTable, rows: rows)
                }
                if display.chart {
                    usageChart = PanelUsageChart(ledger: ledger, prices: snapshot.priceTable, rows: rows, unit: chartUnit)
                }
                macTotalsLine = snapshot.macTotals.map { PanelMacTotalsLine($0, now: now) }
            } else {
                tokenReadingText = "토큰 기록을 읽는 중…"
            }
        }
        if snapshot.isFindingAccounts {
            emptyMessage = nil
        } else if snapshot.accounts.isEmpty {
            emptyMessage = "계정을 찾지 못했어요. 설정에서 계정을 추가하세요."
        } else if accounts.isEmpty {
            emptyMessage = "모든 계정을 숨겼어요."
        }
        if emptyMessage != nil { emptyAction = "설정 열기" }
        footer = PanelFooter(snapshot: snapshot, now: now)
    }
}

/// "토큰 · API 환산 금액": one row per shown Account, each cell its Token Usage
/// over its API-Equivalent Cost for one period. With Mac Totals on, a row adds
/// the Other Macs' tokens of the same login, and a login found only on Other
/// Macs has a row of its own after this Mac's.
public struct PanelTokenTable: Equatable, Sendable {
    public static let title = "토큰 · API 환산 금액"
    /// In the order of `periods`.
    public static let columns = ["오늘", "7일", "30일"]
    public static let periods: [TokenPeriod] = [.today, .last7Days, .last30Days]

    public static let totalName = "합계"

    public var rows: [PanelTokenRow]
    /// "합계" in bold under a divider; only with two or more shown Accounts.
    public var total: PanelTokenRow?
    /// Under the table, only when some cost in it ends in "+".
    public var footnote: String?

    init(ledger: TokenLedger, prices: PriceTable?, rows accounts: [TokenRowSource]) {
        let sums = accounts.map { account in
            Self.periods.map { period in
                (tokens: ledger.usage(account: account.id, period: period).tokenUsage,
                 cost: ledger.cost(account: account.id, period: period, prices: prices))
            }
        }
        rows = zip(accounts, sums).map { account, cells in
            PanelTokenRow(id: account.id, name: account.name, otherMac: account.otherMac, cells: cells.map { PanelTokenCell(tokens: $0.tokens, cost: $0.cost) })
        }
        if accounts.count >= 2 {
            total = PanelTokenRow(id: Self.totalName, name: Self.totalName, cells: Self.periods.indices.map { column in
                PanelTokenCell(
                    tokens: TokenSum.saturating(sums.map { $0[column].tokens }),
                    cost: sums.map { $0[column].cost }.reduce(.zero, +)
                )
            })
        }
        if sums.joined().contains(where: { $0.cost.isLowerBound }) {
            footnote = "+ 단가를 모르는 모델의 토큰은 금액에 넣지 않음"
        }
    }
}

public struct PanelTokenRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Under the name of a login found only on Other Macs: the Mac it comes
    /// from ("MacBook Air", "MacBook Air 외 1대").
    public var otherMac: String?
    /// One per column.
    public var cells: [PanelTokenCell]

    public init(id: String, name: String, otherMac: String? = nil, cells: [PanelTokenCell]) {
        self.id = id
        self.name = name
        self.otherMac = otherMac
        self.cells = cells
    }
}

/// Tokens above ("12.4M"), the cost below in the secondary colour ("$18.20",
/// "$6.10+" when an Unpriced Model's tokens are left out).
public struct PanelTokenCell: Equatable, Sendable {
    public var tokens: String
    public var cost: String

    init(tokens: Int, cost: APIEquivalentCost) {
        self.tokens = NumberFormat.tokens(tokens)
        self.cost = NumberFormat.dollars(cost)
    }
}

/// What the Usage Chart counts. The user switches with two buttons in its
/// header ("금액 | 토큰"); the pick is saved.
public enum ChartUnit: String, Codable, CaseIterable, Sendable {
    case cost
    case tokens

    public var label: String {
        switch self {
        case .cost: "금액"
        case .tokens: "토큰"
        }
    }
}

/// "최근 30일 · 하루 API 환산 금액": one bar per local date, the 30th date back
/// first and today last, in one colour (`Palette.chart`).
public struct PanelUsageChart: Equatable, Sendable {
    public static let dayCount = 30
    /// Dates 0, 7, 14, … from the first bar carry an axis label.
    static let labelEvery = 7

    public var unit: ChartUnit
    public var title: String
    public var bars: [PanelChartBar]
    /// "하루 최고 $26.40", right under the chart. The Y axis is hidden, so this
    /// is the only scale.
    public var peakText: String

    init(ledger: TokenLedger, prices: PriceTable?, rows accounts: [TokenRowSource], unit: ChartUnit) {
        let days = (0..<Self.dayCount).map { ledger.today.adding(days: $0 - (Self.dayCount - 1)) }
        let values: [Double]
        // A tie on the highest value goes to a lower bound, so an Unpriced
        // Model's day keeps its "+" against a day with no use.
        var lowerBounds = Array(repeating: false, count: days.count)
        let texts: [String]
        switch unit {
        case .cost:
            let costs = days.map { day in
                accounts.map { ledger.cost(account: $0.id, day: day, prices: prices) }.reduce(.zero, +)
            }
            values = costs.map(\.dollars)
            lowerBounds = costs.map(\.isLowerBound)
            texts = costs.map(NumberFormat.dollars)
            title = "최근 30일 · 하루 API 환산 금액"
        case .tokens:
            let shown = Set(accounts.map(\.id))
            var totals: [LedgerDay: Int] = [:]
            for (key, counts) in ledger.rows where shown.contains(key.account) {
                totals[key.day] = TokenSum.saturating([totals[key.day] ?? 0, counts.tokenUsage])
            }
            let tokens = days.map { totals[$0] ?? 0 }
            values = tokens.map(Double.init)
            texts = tokens.map(NumberFormat.tokens)
            title = "최근 30일 · 하루 토큰"
        }
        self.unit = unit
        let peak = values.indices.max { (values[$0], lowerBounds[$0] ? 1 : 0) < (values[$1], lowerBounds[$1] ? 1 : 0) } ?? 0
        let highest = values.max() ?? 0
        peakText = "하루 최고 " + texts[peak]
        bars = days.indices.map { index in
            PanelChartBar(
                id: days[index].description,
                share: highest > 0 ? values[index] / highest : 0,
                axisLabel: index % Self.labelEvery == 0 ? Self.monthDay(days[index]) : nil,
                hoverText: Self.monthDay(days[index]) + " (" + Self.weekday(days[index]) + ") · " + texts[index]
            )
        }
    }

    /// "11. 23."
    static func monthDay(_ day: LedgerDay) -> String { "\(day.month). \(day.day)." }

    static func weekday(_ day: LedgerDay) -> String {
        let calendar = Calendar(identifier: .gregorian)
        var utc = calendar
        utc.timeZone = TimeZone(identifier: "UTC")!
        let noon = utc.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))!
        return ResetFormat.weekdays[utc.component(.weekday, from: noon) - 1]
    }
}

public struct PanelChartBar: Equatable, Sendable, Identifiable {
    /// The date, "2026-11-23".
    public var id: String
    /// Its height as a share of the highest bar, 0 to 1.
    public var share: Double
    /// "11. 2." under every seventh bar, nil under the rest.
    public var axisLabel: String?
    /// Shown above the bar under the pointer: "11. 23. (월) · $24.10".
    public var hoverText: String
}

/// The bottom line: when values were last refreshed, and the buttons.
public struct PanelFooter: Equatable, Sendable {
    public static let refreshName = "새로 고침"
    public static let settingsName = "설정"
    public static let quitName = "종료"

    /// "방금 갱신", "N분 전 갱신", "갱신 중…"; blank before any refresh started.
    public var status: String
    /// The refresh icon spins. Pressing it again meanwhile starts nothing:
    /// the engine runs one refresh at a time.
    public var isRefreshing: Bool

    init(snapshot: Snapshot, now: Date) {
        isRefreshing = snapshot.isRefreshing
        if snapshot.isRefreshing {
            status = "갱신 중…"
        } else if let last = snapshot.lastRefreshAt {
            let elapsed = now.timeIntervalSince(last)
            status = elapsed < 60 ? "방금 갱신" : ResetFormat.age(elapsed) + " 갱신"
        } else {
            status = ""
        }
    }
}

public struct PanelAccount: Equatable, Sendable, Identifiable {
    public static let resetCreditsTitle = PanelResetCredits.screenTitle

    public var id: String
    public var provider: Provider
    /// One capital letter on the logo, or nil for the logo alone.
    public var badge: String?
    public var name: String
    public var email: String?
    /// The Plan chip; nil until the first reading.
    public var plan: String?
    /// Session, Weekly, then Model-Scoped Windows as the answer listed them,
    /// then Windows named by their length.
    public var windows: [PanelWindowRow]
    /// "N개 남음" beside `resetCreditsTitle`; nil when the count is not known.
    public var resetCredits: String?
    /// The Reset Credit line and its rows; nil when there is neither a count
    /// nor a claim's result or "다시 확인" to show. Always shown when there is;
    /// no display toggle hides it (spec 4.15).
    public var resetCreditLine: PanelResetCredits?
    /// "불러오는 중…" in place of the rows before the first reading.
    public var loadingText: String?
    public var warning: PanelWarning?

    init(account: AccountSnapshot, spokenName: String, now: Date, timeZone: TimeZone, display: PanelDisplay, offModelLimits: Set<String> = []) {
        id = account.id
        provider = account.provider
        badge = account.badge
        name = account.name
        email = display.email ? account.email : nil
        plan = account.reading?.plan
        let creditCount = PanelResetCredits.count(account, now: now)
        resetCredits = creditCount.map { "\($0)개 남음" }
        let creditLine = PanelResetCredits(account: account, count: creditCount, now: now, timeZone: timeZone)
        resetCreditLine = creditLine.isShown ? creditLine : nil
        let health = account.health(at: now)
        loadingText = health == .loading ? "불러오는 중…" : nil
        warning = PanelWarning(health: health, valueCapturedAt: account.reading?.capturedAt, now: now)
        if warning?.offersRelogin == true { warning?.reloginName = spokenName + " " + PanelWarning.reloginTitle }
        let stale = account.isStale(at: now)
        // The warning line already says "17분 전 값", so a "~" on each row would repeat it.
        let ageShownBelow = warning != nil && account.reading != nil
        let reading = account.reading.map { ReadingRules.decayed($0, at: now) }
        windows = (reading?.windows ?? [])
            .filter { Self.rank($0) != 2 || !offModelLimits.contains($0.id) }
            .enumerated()
            .sorted { (Self.rank($0.element), $0.offset) < (Self.rank($1.element), $1.offset) }
            .map { PanelWindowRow(window: $0.element, isStale: stale, ageShownBelow: ageShownBelow, capturedAt: reading?.capturedAt ?? now, now: now, timeZone: timeZone, display: display) }
    }

    static func rank(_ window: UsageWindow) -> Int {
        if window.id == UsageWindow.sessionID { return 0 }
        if window.id == UsageWindow.weeklyID { return 1 }
        if window.id.hasPrefix(UsageWindow.modelScopedID("")) { return 2 }
        return 3
    }
}

/// The line under an Account's rows when its value cannot be trusted. An expired
/// login shows at once; a failed connection or an unreadable answer only once
/// the value is stale (`AccountSnapshot.health`). Drawn with an orange triangle
/// (`Palette.warning`).
public struct PanelWarning: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case loginExpired
        case connectionFailed
        case unreadableResponse
    }

    public var kind: Kind
    /// "17분 전 값 · 로그인 만료", or "로그인 만료" with no value at all.
    public var text: String

    /// Only a login the user can renew earns the "다시 로그인" action.
    public var offersRelogin: Bool { kind == .loginExpired }
    public static let reloginTitle = "다시 로그인"
    /// The button beside the text, or nil.
    public var relogin: String? { offersRelogin ? Self.reloginTitle : nil }
    /// Its VoiceOver name, "claude-sub 다시 로그인".
    public var reloginName: String?

    init?(health: AccountHealth, valueCapturedAt: Date?, now: Date) {
        let reason: String
        switch health {
        case .loginExpired: (kind, reason) = (.loginExpired, "로그인 만료")
        case .connectionFailed: (kind, reason) = (.connectionFailed, "연결 안 됨")
        case .unreadableResponse: (kind, reason) = (.unreadableResponse, "응답 오류")
        case .loading, .normal, .stale: return nil
        }
        if let valueCapturedAt {
            text = ResetFormat.age(now.timeIntervalSince(valueCapturedAt)) + " 값 · " + reason
        } else {
            text = reason
        }
    }
}

public struct PanelWindowRow: Equatable, Sendable, Identifiable {
    public var id: String
    /// "5시간", "주간", a model's name ("Fable") or a length ("2일").
    public var name: String
    /// The whole percent left, rounded down. The colour step follows it.
    public var shareLeft: Int
    /// The share shown and filled by the bar: `shareLeft`, or with "사용량 표시"
    /// on "사용한 양" the share used, 100 − `shareLeft`.
    public var share: Int
    /// "72%", "28% 사용" for the share used, "~" in front for a Stale Reading
    /// unless the warning line under the Account gives its age.
    public var percentText: String
    /// The share shown is the share used ("사용량 표시" on "사용한 양"), whose text
    /// is wider.
    public var showsShareUsed: Bool
    /// A colour step, or grey for a Stale Reading. Never `.neutral`.
    public var tone: MenuBarTone
    /// As "재설정 시각" writes it (`ResetFormat`), blank when unknown.
    public var resetText: String
    /// "주간, 72% 남음, 월 03:59 재설정" ("28% 사용" for the share used); a stale
    /// row adds its value's age, since grey and "~" are not read out.
    public var accessibilityLabel: String

    init(window: UsageWindow, isStale: Bool, ageShownBelow: Bool = false, capturedAt: Date, now: Date, timeZone: TimeZone, display: PanelDisplay = PanelDisplay()) {
        id = window.id
        switch window.id {
        case UsageWindow.sessionID: name = "5시간"
        case UsageWindow.weeklyID: name = "주간"
        default: name = window.label.isEmpty ? window.id : window.label
        }
        shareLeft = PercentFormat.left(used: window.used)
        share = PercentFormat.shown(used: window.used, as: display.usageShown)
        showsShareUsed = display.usageShown == .used
        let shown = display.usageShown == .used ? "\(share)% 사용" : "\(share)%"
        percentText = isStale && !ageShownBelow ? "~" + shown : shown
        tone = isStale ? .stale : .level(UsageLevel(left: shareLeft))
        resetText = ResetFormat.text(for: window, now: now, timeZone: timeZone, style: display.resetTimes)
        var spoken = [name, "\(share)% " + MenuBarAccessibility.word(display.usageShown)]
        if isStale { spoken.append(ResetFormat.age(now.timeIntervalSince(capturedAt)) + " 값") }
        if !resetText.isEmpty { spoken.append(resetText + " 재설정") }
        accessibilityLabel = spoken.joined(separator: ", ")
    }

    /// Bars are drawn with round caps, and an empty one would vanish; five
    /// points keeps a nearly spent Window visible.
    public static let minimumBarLength: Double = 5

    /// How long the filled part is on a track `track` points long.
    public func barLength(track: Double) -> Double {
        max(Self.minimumBarLength, track * Double(share) / 100)
    }
}

/// What VoiceOver reads for the Menu-Bar Item, which shows only logos and
/// numbers: each shown Account by name with its Weekly share, left or used as
/// the menu bar shows it.
public enum MenuBarAccessibility {
    public static func label(snapshot: Snapshot, now: Date, usageShown: UsageShown = .left) -> String {
        let entries = MenuBarModel(snapshot: snapshot, now: now, usageShown: usageShown).items
        let parts = entries.compactMap { entry -> String? in
            guard let account = snapshot.accounts.first(where: { $0.id == entry.accountID }) else { return nil }
            var part: String
            if entry.tone == .neutral {
                part = account.name + " 주간 값 없음"
            } else {
                part = account.name + " 주간 " + entry.text.replacingOccurrences(of: "~", with: "") + " " + word(usageShown)
            }
            // Grey and "~" are not read out: a stale value says its age, with or
            // without a Weekly Window to name, and an expired login says so.
            if account.isStale(at: now), let reading = account.reading {
                part += " " + ResetFormat.age(now.timeIntervalSince(reading.capturedAt)) + " 값"
            }
            if account.problem == .loginExpired { part += " 로그인 만료" }
            return part
        }
        return (["AI 사용량"] + parts).joined(separator: ", ")
    }

    /// What follows a spoken share: "72% 남음", "28% 사용".
    static func word(_ usageShown: UsageShown) -> String {
        usageShown == .left ? "남음" : "사용"
    }
}
