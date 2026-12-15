import Foundation

/// The "한도 재설정 N회" chip of an Account block and the popover of rows it
/// opens. The app draws it and decides nothing: every string, which buttons
/// are on and what the confirmation dialog says come from here (spec 4.15).
public struct PanelResetCredits: Equatable, Sendable {
    public static let loadingText = "불러오는 중…"
    public static let failedText = "목록을 불러오지 못했어요"
    public static let confirmButton = "재설정"
    /// The dialog's default button; Esc picks it too. It sends nothing.
    public static let cancelButton = "취소"
    /// How long "재설정했어요" stays after a claim worked.
    public static let claimedShownFor: TimeInterval = 5
    /// The button beside the result of a claim with no known result.
    public static let recheckTitle = "다시 확인"

    /// "2개 남음", "0개 남음"; nil when the count is not known, and the line
    /// then holds only a claim's result (never "0개 남음" for a count unknown).
    public var countText: String?
    /// One or more left: the chip opens the popover of rows.
    public var canExpand: Bool
    /// How many are left; nil when not known.
    public var count: Int?
    /// The chip at the right end of the line: "2회 사용 가능", "0회"; empty
    /// with no count (`chipName`). The line's name is `screenTitle`.
    public var chipText: String
    /// A chip with none left is drawn dimmed and cannot be pressed.
    public var isChipEnabled: Bool { canExpand }
    /// The chip's VoiceOver name, "한도 재설정 2회 사용 가능" (`spokenName`).
    public var accessibilityLabel: String
    /// The chip text's colour step: that of the live credit that expires
    /// first, green when none of them expires. Nil, the default text colour,
    /// when no expiry is known: a list not read yet, a failed read with no
    /// list before it, a count with an empty list, or none left ("0회").
    public var chipLevel: UsageLevel?
    /// Empty until the rows are read.
    public var rows: [PanelResetCreditRow]
    /// "불러오는 중…" or "목록을 불러오지 못했어요" in place of the rows.
    public var statusText: String?
    /// What came of the latest claim; "재설정했어요" only for its first five seconds.
    public var resultText: String?
    /// "다시 확인" beside the result while a claim of this run has no known
    /// result, whatever the rows and the count say: it asks with that credit's
    /// own dialog and claims it again under the same request id.
    public var recheck: PanelResetCreditRow?

    /// Whether the line has anything to show: a count, a claim's result, or "다시 확인".
    var isShown: Bool { countText != nil || resultText != nil || recheck != nil }

    init(account: AccountSnapshot, count: Int?, now: Date, timeZone: TimeZone) {
        let list = account.resetCreditList
        countText = count.map { "\($0)개 남음" }
        canExpand = (count ?? 0) >= 1
        self.count = count
        chipText = Self.chipName(count: count)
        accessibilityLabel = Self.spokenName(count: count)
        let claiming = list.claimingID
        // No row is used while the list is read again (after a claim too) or a
        // claim has no known result.
        let hold: PanelResetCreditRow.Hold? = list.unconfirmed != nil ? .unconfirmed : list.isLoading || list.isReadingAfterClaim ? .loading : nil
        // What a dialog opened from the line claims: this owner (or, before the
        // owner is known, this login) and, for "다시 확인", this request id.
        func target(_ credit: String, requestID: String?) -> ResetClaimTarget {
            ResetClaimTarget(account: account.id, service: account.provider, owner: list.owner, login: list.owner == nil ? list.login : nil, credit: credit, requestID: requestID)
        }
        let live = Self.live(list.items ?? [], provider: account.provider, now: now)
        // After a failed read the list from before still gives the chip its
        // step, but the popover shows the failure and none of its rows.
        rows = list.loadFailed ? [] : live.enumerated().map { index, item in
            var row = PanelResetCreditRow(item: item, target: target(item.id, requestID: nil), accountName: account.name, provider: account.provider, claiming: claiming, hold: hold, timeZone: timeZone)
            row.number(index + 1, now: now, timeZone: timeZone)
            return row
        }
        if canExpand, !live.isEmpty {
            chipLevel = ResetCreditStage.level(expiresAt: live.compactMap(\.expiresAt).min(), now: now)
        }
        if let unconfirmed = list.unconfirmed, let requestID = list.unconfirmedRequestID {
            var row = PanelResetCreditRow(item: unconfirmed, target: target(unconfirmed.id, requestID: requestID), accountName: account.name, provider: account.provider, claiming: claiming, hold: nil, timeZone: timeZone)
            if claiming != unconfirmed.id {
                row.useTitle = Self.recheckTitle
                row.useAccessibilityName = Self.recheckTitle
            }
            row.isUseEnabled = claiming == nil && !list.isReadingAfterClaim
            row.level = ResetCreditStage.level(expiresAt: unconfirmed.expiresAt, now: now)
            recheck = row
        }
        if list.isLoading {
            statusText = Self.loadingText
        } else if list.loadFailed {
            statusText = Self.failedText
        } else if list.items == nil {
            statusText = Self.loadingText
        }
        if claiming == nil, let outcome = list.outcome {
            resultText = Self.text(outcome, at: list.outcomeAt, now: now)
        }
    }

    /// What the line counts and lists. A Claude grant past its `ends_at` is
    /// left out at once, before any read drops it; Codex's rows are the
    /// credits its server lists as available, whatever this Mac's clock says.
    static func live(_ items: [ResetCreditItem], provider: Provider, now: Date) -> [ResetCreditItem] {
        items.filter { $0.count >= 1 && (provider == .codex || ($0.expiresAt.map { $0 > now } ?? true)) }
    }

    /// Claude's count is its live grants' resets, so a grant that ends between
    /// reads leaves the count with its row. The engine keeps the grants and
    /// the count unknown together, so with no grants the count is what it was
    /// given. Codex's is the count its usage answer gave.
    static func count(_ account: AccountSnapshot, now: Date) -> Int? {
        guard account.provider == .claude, let items = account.resetCreditList.items else { return account.resetCredits }
        return live(items, provider: .claude, now: now).resetCount
    }

    static func text(_ outcome: ResetClaimOutcome, at: Date?, now: Date) -> String? {
        switch outcome {
        case .claimed:
            guard let at, now.timeIntervalSince(at) < claimedShownFor else { return nil }
            return "재설정했어요"
        case .nothingToReset: return "지금은 재설정할 한도가 없어요"
        case .noLongerAvailable: return "이 크레딧은 더는 쓸 수 없어요"
        case .otherFirst: return "다른 크레딧을 먼저 써야 해요. 아무것도 쓰지 않았어요."
        case .notNow: return "지금은 쓸 수 없어요. 잠시 뒤 다시 시도해 주세요."
        case .unknown: return "결과를 확인하지 못했어요. 다시 누르면 같은 요청으로 확인해요."
        case .forbidden: return "이 로그인으로는 크레딧을 쓸 수 없어요. 다시 로그인해 주세요."
        case .notSent: return "재설정하지 못했어요. 다시 시도해 주세요."
        case .alreadySettled: return "이미 확인이 끝난 요청이에요. 아무것도 보내지 않았어요."
        case .pending: return "확인 중인 재설정이 있어요. 아무것도 보내지 않았어요."
        // The block's warning line says it, with "다시 로그인".
        case .loginExpired: return nil
        }
    }
}

/// A row of the popover: its number in a circle, the kind in bold over
/// "<만료>까지", and on the right the time left until it expires.
public struct PanelResetCreditRow: Equatable, Sendable, Identifiable {
    public static let useTitle = "사용"
    public static let claimingTitle = "재설정 중…"
    public static let unusableName = "지금은 쓸 수 없음"
    public static let unconfirmedName = "확인 중인 재설정이 있어요"

    /// Why every "사용" of the line is off for now.
    enum Hold {
        /// The list is being read again, or the reads after a claim are out;
        /// the rows may be gone once they are in.
        case loading
        /// A claim has no known result; only "다시 확인" may send.
        case unconfirmed
    }

    /// The credit or grant id.
    public var id: String
    /// What "재설정" in this row's dialog claims (`UsageEngine.claimResetCredit`).
    public var target: ResetClaimTarget
    /// "주간 재설정", "Fable 재설정 ×3".
    public var kindText: String
    /// "12월 16일 13:59까지", "만료 없음".
    public var expiryText: String
    /// "주간 재설정 · 12월 16일 13:59까지".
    public var text: String
    /// When it expires; nil when it never does.
    public var expiresAt: Date?
    /// 1, 2, … down the popover, drawn in a circle.
    public var number = 0
    /// "3개월 6일", "8일 5시간", "5시간 20분"; blank when it never expires.
    public var timeLeftText = ""
    /// "1, 주간 재설정, 12월 11일 07:00까지, 8일 5시간 남음".
    public var accessibilityLabel = ""
    /// The colour of its number's circle, from the time left until it expires
    /// (`ResetCreditStage`). Set with the time left, by `number`.
    public var level: UsageLevel = .green
    /// "사용", or "재설정 중…" on the row whose claim is out.
    public var useTitle: String
    public var isUseEnabled: Bool
    /// The "사용" button's VoiceOver name.
    public var useAccessibilityName: String
    /// "<계정 이름>의 한도를 지금 재설정할까요?"
    public var confirmTitle: String
    /// "<채울 한도>를 지금 채워요. 되돌릴 수 없어요."
    public var confirmMessage: String

    init(item: ResetCreditItem, target: ResetClaimTarget, accountName: String, provider: Provider, claiming: String?, hold: Hold? = nil, timeZone: TimeZone) {
        id = item.id
        self.target = target
        kindText = Self.kindName(item.kind) + (item.count >= 2 ? " ×\(item.count)" : "")
        expiresAt = item.expiresAt
        expiryText = item.expiresAt.map { Self.localMoment($0, timeZone: timeZone) + "까지" } ?? "만료 없음"
        text = kindText + " · " + expiryText
        if claiming == item.id {
            useTitle = Self.claimingTitle
            useAccessibilityName = Self.claimingTitle
        } else if hold == .unconfirmed {
            useTitle = Self.useTitle
            useAccessibilityName = Self.unconfirmedName
        } else {
            useTitle = Self.useTitle
            useAccessibilityName = item.isUsable ? text + " " + Self.useTitle : Self.unusableName
        }
        isUseEnabled = claiming == nil && hold == nil && item.isUsable
        confirmTitle = accountName + "의 한도를 지금 재설정할까요?"
        confirmMessage = Self.refills(provider: provider, clears: item.clears) + "를 지금 채워요. 되돌릴 수 없어요."
    }

    mutating func number(_ number: Int, now: Date, timeZone: TimeZone) {
        self.number = number
        level = ResetCreditStage.level(expiresAt: expiresAt, now: now)
        var spoken = ["\(number)", kindText, expiryText]
        if let expiry = expiresAt {
            timeLeftText = Self.timeLeft(until: expiry, now: now, timeZone: timeZone)
            spoken.append(timeLeftText == Self.soon ? Self.soon + " 만료" : timeLeftText + " 남음")
        }
        accessibilityLabel = spoken.joined(separator: ", ")
    }

    static let soon = "곧"

    /// The two largest whole units left, rounded down, a zero second one
    /// dropped: "3개월 6일" from a month on, "8일 5시간" from a day on, else
    /// "5시간 20분"; "곧" under a minute. Months are counted on the local
    /// calendar, so they are as long as the months they cross.
    static func timeLeft(until expiry: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: now, to: expiry)
        let (months, days, hours, minutes) = (parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
        func pair(_ first: Int, _ firstUnit: String, _ second: Int, _ secondUnit: String) -> String {
            second == 0 ? "\(first)\(firstUnit)" : "\(first)\(firstUnit) \(second)\(secondUnit)"
        }
        if months >= 1 { return pair(months, "개월", days, "일") }
        if days >= 1 { return pair(days, "일", hours, "시간") }
        if hours >= 1 { return pair(hours, "시간", minutes, "분") }
        return minutes >= 1 ? "\(minutes)분" : soon
    }

    static func kindName(_ kind: ResetCreditKind) -> String {
        switch kind {
        case .session: "5시간 재설정"
        case .weekly: "주간 재설정"
        case .fable: "Fable 재설정"
        case .full: "전체 재설정"
        }
    }

    /// Codex's credits fill every limit. Claude's grant fills what `clears`
    /// names; one name we do not know makes it "사용 한도".
    static func refills(provider: Provider, clears: [String]?) -> String {
        guard provider == .claude else { return "5시간·주간 한도" }
        let names = ["five_hour": "5시간", "seven_day": "주간", "seven_day_overage_included": "Fable"]
        let clears = clears ?? []
        guard !clears.isEmpty, clears.allSatisfy({ names[$0] != nil }) else { return "사용 한도" }
        let ordered = ["five_hour", "seven_day", "seven_day_overage_included"].filter(clears.contains).compactMap { names[$0] }
        return ordered.joined(separator: "·") + " 한도"
    }

    /// "12월 11일 07:00" in the local zone.
    static func localMoment(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        return "\(parts.month ?? 0)월 \(parts.day ?? 0)일 " + String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}
