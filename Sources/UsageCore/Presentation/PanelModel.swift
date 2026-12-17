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
    /// "Open Settings", a button under `emptyMessage`.
    public var emptyAction: String?
    public var footer: PanelFooter
    /// Tokens and API-Equivalent Cost by shown Account; nil until the first
    /// read of the logs ends, or with no Account shown.
    public var tokenTable: PanelTokenTable?
    /// "Reading token logs…" where the table and chart go, while the first read
    /// of the logs runs (before it, too: the ledger is not there yet).
    public var tokenReadingText: String?
    /// The last 30 dates' totals over the shown Accounts; nil when the table is.
    public var usageChart: PanelUsageChart?
    /// Under the table and chart while Mac Totals is on and either is shown.
    public var macTotalsLine: PanelMacTotalsLine?
    /// Above the footer, outside the part that scrolls; empty with nothing to say.
    public var updateLines: [PanelUpdateLine]

    /// `chartUnit` is the user's last pick of the chart's two units (`AppSettings.chartUnit`),
    /// `display` the items the user left on (`AppSettings.display`), the same for every Account.
    /// `offModelLimits` holds, by Account id, the Model-Scoped Windows switched
    /// off on that Account's screen (`AppSettings.offModelLimits`); the menu bar
    /// shows the Weekly Window and does not read it.
    /// `homeDirectory` writes a folder under it as "~/…" where two Accounts
    /// share a name and VoiceOver has to tell them apart.
    public init(snapshot: Snapshot, now: Date, timeZone: TimeZone, chartUnit: ChartUnit = .cost, display: PanelDisplay = PanelDisplay(), offModelLimits: [String: Set<String>] = [:], homeDirectory: String = "", updates: UpdateStatus = UpdateStatus()) {
        updateLines = PanelUpdateLine.lines(updates)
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
                tokenReadingText = localized("토큰 기록을 읽는 중…", en: "Reading token logs…")
            }
        }
        if snapshot.isFindingAccounts {
            emptyMessage = nil
        } else if snapshot.accounts.isEmpty {
            emptyMessage = localized("계정을 찾지 못했어요. 설정에서 계정을 추가하세요.", en: "No accounts found. Add one in Settings.")
        } else if accounts.isEmpty {
            emptyMessage = localized("모든 계정을 숨겼어요.", en: "All accounts are hidden.")
        }
        if emptyMessage != nil { emptyAction = localized("설정 열기", en: "Open Settings") }
        footer = PanelFooter(snapshot: snapshot, now: now)
    }
}

/// "Tokens · API-equivalent cost": one row per shown Account, each cell its Token Usage
/// over its API-Equivalent Cost for one period. With Mac Totals on, a row adds
/// the Other Macs' tokens of the same login, and a login found only on Other
/// Macs has a row of its own after this Mac's.
public struct PanelTokenTable: Equatable, Sendable {
    public static var title: String { localized("토큰 · API 환산 금액", en: "Tokens · API-equivalent cost") }
    /// In the order of `periods`.
    public static var columns: [String] {
        switch AppLanguage.current {
        case .korean: ["오늘", "7일", "30일"]
        case .english: ["Today", "7 days", "30 days"]
        }
    }
    public static let periods: [TokenPeriod] = [.today, .last7Days, .last30Days]

    public static var totalName: String { localized("합계", en: "Total") }
    /// The total row's id, the same in every language. The colon keeps it
    /// apart from every Account id, and from the `mac:` rows.
    public static let totalID = ":total"

    public var rows: [PanelTokenRow]
    /// "Total" in bold under a divider; only with two or more shown Accounts.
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
            total = PanelTokenRow(id: Self.totalID, name: Self.totalName, cells: Self.periods.indices.map { column in
                PanelTokenCell(
                    tokens: TokenSum.saturating(sums.map { $0[column].tokens }),
                    cost: sums.map { $0[column].cost }.reduce(.zero, +)
                )
            })
        }
        if sums.joined().contains(where: { $0.cost.isLowerBound }) {
            footnote = localized("+ 단가를 모르는 모델의 토큰은 금액에 넣지 않음", en: "+ Tokens of models without a known price are not in the cost")
        }
    }
}

public struct PanelTokenRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Under the name of a login found only on Other Macs: the Mac it comes
    /// from ("MacBook Air", "MacBook Air + 1 more").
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
/// header ("Cost | Tokens"); the pick is saved.
public enum ChartUnit: String, Codable, CaseIterable, Sendable {
    case cost
    case tokens

    public var label: String {
        switch self {
        case .cost: localized("금액", en: "Cost")
        case .tokens: localized("토큰", en: "Tokens")
        }
    }
}

/// "Last 30 days · daily API-equivalent cost": one bar per local date, the 30th date back
/// first and today last, in one colour (`Palette.chart`).
public struct PanelUsageChart: Equatable, Sendable {
    public static let dayCount = 30
    /// Dates 0, 7, 14, … from the first bar carry an axis label.
    static let labelEvery = 7

    public var unit: ChartUnit
    public var title: String
    public var bars: [PanelChartBar]
    /// "Daily peak $26.40", right under the chart. The Y axis is hidden, so this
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
            title = localized("최근 30일 · 하루 API 환산 금액", en: "Last 30 days · daily API-equivalent cost")
        case .tokens:
            let shown = Set(accounts.map(\.id))
            var totals: [LedgerDay: Int] = [:]
            for (key, counts) in ledger.rows where shown.contains(key.account) {
                totals[key.day] = TokenSum.saturating([totals[key.day] ?? 0, counts.tokenUsage])
            }
            let tokens = days.map { totals[$0] ?? 0 }
            values = tokens.map(Double.init)
            texts = tokens.map(NumberFormat.tokens)
            title = localized("최근 30일 · 하루 토큰", en: "Last 30 days · daily tokens")
        }
        self.unit = unit
        let peak = values.indices.max { (values[$0], lowerBounds[$0] ? 1 : 0) < (values[$1], lowerBounds[$1] ? 1 : 0) } ?? 0
        let highest = values.max() ?? 0
        peakText = localized("하루 최고 ", en: "Daily peak ") + texts[peak]
        bars = days.indices.map { index in
            PanelChartBar(
                id: days[index].description,
                share: highest > 0 ? values[index] / highest : 0,
                axisLabel: index % Self.labelEvery == 0 ? Self.monthDay(days[index]) : nil,
                hoverText: Self.monthDay(days[index]) + " (" + Self.weekday(days[index]) + ") · " + texts[index]
            )
        }
    }

    /// "Nov 23"; "11. 23." in Korean.
    static func monthDay(_ day: LedgerDay) -> String {
        switch AppLanguage.current {
        case .korean: "\(day.month). \(day.day)."
        case .english: ResetFormat.monthName(day.month) + " \(day.day)"
        }
    }

    static func weekday(_ day: LedgerDay) -> String {
        let calendar = Calendar(identifier: .gregorian)
        var utc = calendar
        utc.timeZone = TimeZone(identifier: "UTC")!
        let noon = utc.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))!
        return ResetFormat.weekdayName(utc.component(.weekday, from: noon))
    }
}

public struct PanelChartBar: Equatable, Sendable, Identifiable {
    /// The date, "2026-11-23".
    public var id: String
    /// Its height as a share of the highest bar, 0 to 1.
    public var share: Double
    /// "Nov 2" under every seventh bar, nil under the rest.
    public var axisLabel: String?
    /// Shown above the bar under the pointer: "Nov 23 (Mon) · $24.10".
    public var hoverText: String
}

/// The bottom line: when values were last refreshed, and the buttons.
public struct PanelFooter: Equatable, Sendable {
    public static var refreshName: String { localized("새로 고침", en: "Refresh") }
    public static var settingsName: String { localized("설정", en: "Settings") }
    public static var quitName: String { localized("종료", en: "Quit") }

    /// "Updated just now", "Updated 4m ago", "Updating…"; blank before any refresh started.
    public var status: String
    /// The refresh icon spins. Pressing it again meanwhile starts nothing:
    /// the engine runs one refresh at a time.
    public var isRefreshing: Bool

    init(snapshot: Snapshot, now: Date) {
        isRefreshing = snapshot.isRefreshing
        if snapshot.isRefreshing {
            status = localized("갱신 중…", en: "Updating…")
        } else if let last = snapshot.lastRefreshAt {
            let elapsed = now.timeIntervalSince(last)
            switch AppLanguage.current {
            case .korean: status = elapsed < 60 ? "방금 갱신" : ResetFormat.age(elapsed) + " 갱신"
            case .english: status = "Updated " + (elapsed < 60 ? "just now" : ResetFormat.age(elapsed))
            }
        } else {
            status = ""
        }
    }
}

public struct PanelAccount: Equatable, Sendable, Identifiable {
    public static var resetCreditsTitle: String { PanelResetCredits.screenTitle }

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
    /// "N left" beside `resetCreditsTitle`; nil when the count is not known.
    public var resetCredits: String?
    /// The Reset Credit line and its rows; nil when there is neither a count
    /// nor a claim's result or "Check Again" to show. Always shown when there is;
    /// no display toggle hides it.
    public var resetCreditLine: PanelResetCredits?
    /// "Loading…" in place of the rows before the first reading.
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
        resetCredits = creditCount.map(PanelResetCredits.countText)
        let creditLine = PanelResetCredits(account: account, count: creditCount, now: now, timeZone: timeZone)
        resetCreditLine = creditLine.isShown ? creditLine : nil
        let health = account.health(at: now)
        loadingText = health == .loading ? PanelResetCredits.loadingText : nil
        warning = PanelWarning(health: health, valueCapturedAt: account.reading?.capturedAt, now: now)
        if warning?.offersRelogin == true { warning?.reloginName = PanelWarning.reloginName(spokenName) }
        let stale = account.isStale(at: now)
        // The warning line already says "From 17m ago", so a "~" on each row would repeat it.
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
    /// "From 17m ago · Login expired", or "Login expired" with no value at all.
    public var text: String

    /// Only a login the user can renew earns the "Sign In Again" action.
    public var offersRelogin: Bool { kind == .loginExpired }
    public static var reloginTitle: String { localized("다시 로그인", en: "Sign In Again") }
    /// The button beside the text, or nil.
    public var relogin: String? { offersRelogin ? Self.reloginTitle : nil }
    /// Its VoiceOver name, "Sign in to claude-sub again".
    public var reloginName: String?

    static func reloginName(_ spokenName: String) -> String {
        switch AppLanguage.current {
        case .korean: spokenName + " " + reloginTitle
        case .english: "Sign in to " + spokenName + " again"
        }
    }

    init?(health: AccountHealth, valueCapturedAt: Date?, now: Date) {
        let reason: String
        switch health {
        case .loginExpired: (kind, reason) = (.loginExpired, localized("로그인 만료", en: "Login expired"))
        case .connectionFailed: (kind, reason) = (.connectionFailed, localized("연결 안 됨", en: "Can't connect"))
        case .unreadableResponse: (kind, reason) = (.unreadableResponse, localized("응답 오류", en: "Bad response"))
        case .loading, .normal, .stale: return nil
        }
        if let valueCapturedAt {
            let age = ResetFormat.age(now.timeIntervalSince(valueCapturedAt))
            switch AppLanguage.current {
            case .korean: text = age + " 값 · " + reason
            case .english: text = "From " + age + " · " + reason
            }
        } else {
            text = reason
        }
    }
}

public struct PanelWindowRow: Equatable, Sendable, Identifiable {
    public var id: String
    /// "5-hour", "Weekly", a model's name ("Fable") or a length ("2-day").
    public var name: String
    /// The whole percent left, rounded down. The colour step follows it.
    public var shareLeft: Int
    /// The share shown and filled by the bar: `shareLeft`, or with "Show usage as"
    /// on "Used" the share used, 100 − `shareLeft`.
    public var share: Int
    /// "72%", "28% used" for the share used, "~" in front for a Stale Reading
    /// unless the warning line under the Account gives its age.
    public var percentText: String
    /// The share shown is the share used ("Show usage as" on "Used"), whose text
    /// is wider.
    public var showsShareUsed: Bool
    /// A colour step, or grey for a Stale Reading. Never `.neutral`.
    public var tone: MenuBarTone
    /// As "Reset times" writes it (`ResetFormat`), blank when unknown.
    public var resetText: String
    /// "Weekly, 72% left, resets Mon 03:59" ("28% used" for the share used); a stale
    /// row adds its value's age, since grey and "~" are not read out.
    public var accessibilityLabel: String

    init(window: UsageWindow, isStale: Bool, ageShownBelow: Bool = false, capturedAt: Date, now: Date, timeZone: TimeZone, display: PanelDisplay = PanelDisplay()) {
        id = window.id
        switch window.id {
        case UsageWindow.sessionID: name = localized("5시간", en: "5-hour")
        case UsageWindow.weeklyID: name = localized("주간", en: "Weekly")
        default:
            // A length's name comes from the id, not the saved label, which
            // keeps the name it was saved with.
            if let length = UsageWindow.length(ofID: window.id) {
                name = length.shownName
            } else {
                name = window.label.isEmpty ? window.id : window.label
            }
        }
        shareLeft = PercentFormat.left(used: window.used)
        share = PercentFormat.shown(used: window.used, as: display.usageShown)
        showsShareUsed = display.usageShown == .used
        let shown = display.usageShown == .used ? "\(share)% " + MenuBarAccessibility.word(.used) : "\(share)%"
        percentText = isStale && !ageShownBelow ? "~" + shown : shown
        tone = isStale ? .stale : .level(UsageLevel(left: shareLeft))
        resetText = ResetFormat.text(for: window, now: now, timeZone: timeZone, style: display.resetTimes)
        var spoken = [name, "\(share)% " + MenuBarAccessibility.word(display.usageShown)]
        if isStale { spoken.append(MenuBarAccessibility.valueAge(now.timeIntervalSince(capturedAt))) }
        if !resetText.isEmpty {
            let reset = ResetFormat.text(for: window, now: now, timeZone: timeZone, style: display.resetTimes, spoken: true)
            spoken.append(localized(reset + " 재설정", en: "resets " + reset))
        }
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
/// the menu bar shows it, and last the update badge, which is drawn only.
public enum MenuBarAccessibility {
    public static func label(snapshot: Snapshot, now: Date, usageShown: UsageShown = .left, updates: UpdateStatus = UpdateStatus()) -> String {
        let model = MenuBarModel(snapshot: snapshot, now: now, usageShown: usageShown, updates: updates)
        let entries = model.items
        let parts = entries.compactMap { entry -> String? in
            guard let account = snapshot.accounts.first(where: { $0.id == entry.accountID }) else { return nil }
            var part: String
            let weekly = account.name + " " + localized("주간", en: "weekly")
            if entry.tone == .neutral {
                part = weekly + localized(" 값 없음", en: ", no value")
            } else {
                part = weekly + " " + entry.text.replacingOccurrences(of: "~", with: "") + " " + word(usageShown)
            }
            // Grey and "~" are not read out: a stale value says its age, with or
            // without a Weekly Window to name, and an expired login says so.
            if account.isStale(at: now), let reading = account.reading {
                part += " " + valueAge(now.timeIntervalSince(reading.capturedAt))
            }
            if account.problem == .loginExpired { part += localized(" 로그인 만료", en: " login expired") }
            return part
        }
        let update = model.showsUpdateBadge ? [updateAvailable] : []
        return ([localized("AI 사용량", en: "AI usage")] + parts + update).joined(separator: ", ")
    }


    static var updateAvailable: String { localized("업데이트 있음", en: "update available") }

    /// What follows a spoken share: "72% left", "28% used".
    static func word(_ usageShown: UsageShown) -> String {
        usageShown == .left ? localized("남음", en: "left") : localized("사용", en: "used")
    }

    /// How old a stale value is, read out: "from 17 minutes ago".
    static func valueAge(_ age: TimeInterval) -> String {
        let text = ResetFormat.age(age, spoken: true)
        return localized(text + " 값", en: "from " + text)
    }
}
