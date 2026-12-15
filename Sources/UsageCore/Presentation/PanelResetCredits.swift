import Foundation

/// The "Reset credits" chip of an Account block and the popover of rows it
/// opens. The app draws it and decides nothing: every string, which buttons
/// are on and what the confirmation dialog says come from here.
public struct PanelResetCredits: Equatable, Sendable {
    public static var loadingText: String { localized("불러오는 중…", en: "Loading…") }
    public static var failedText: String { localized("목록을 불러오지 못했어요", en: "Couldn't load the list") }
    public static var confirmButton: String { localized("재설정", en: "Reset") }
    /// The dialog's default button; Esc picks it too. It sends nothing.
    public static var cancelButton: String { localized("취소", en: "Cancel") }
    /// How long "Reset done" stays after a claim worked.
    public static let claimedShownFor: TimeInterval = 5
    /// The button beside the result of a claim with no known result.
    public static var recheckTitle: String { localized("다시 확인", en: "Check Again") }

    static func countText(_ count: Int) -> String {
        localized("\(count)개 남음", en: "\(count) left")
    }

    /// "2 left", "0 left"; nil when the count is not known, and the line
    /// then holds only a claim's result (never "0 left" for a count unknown).
    public var countText: String?
    /// One or more left: the chip opens the popover of rows.
    public var canExpand: Bool
    /// How many are left; nil when not known.
    public var count: Int?
    /// The chip at the right end of the line: "2 available", "None"; empty
    /// with no count (`chipName`). The line's name is `screenTitle`.
    public var chipText: String
    /// A chip with none left is drawn dimmed and cannot be pressed.
    public var isChipEnabled: Bool { canExpand }
    /// The chip's VoiceOver name, "Reset credits, 2 available" (`spokenName`).
    public var accessibilityLabel: String
    /// The chip text's colour step: that of the live credit that expires
    /// first, green when none of them expires. Nil, the default text colour,
    /// when no expiry is known: a list not read yet, a failed read with no
    /// list before it, a count with an empty list, or none left ("None").
    public var chipLevel: UsageLevel?
    /// Empty until the rows are read.
    public var rows: [PanelResetCreditRow]
    /// "Loading…" or "Couldn't load the list" in place of the rows.
    public var statusText: String?
    /// What came of the latest claim; "Reset done" only for its first five seconds.
    public var resultText: String?
    /// "Check Again" beside the result while a claim of this run has no known
    /// result, whatever the rows and the count say: it asks with that credit's
    /// own dialog and claims it again under the same request id.
    public var recheck: PanelResetCreditRow?

    /// Whether the line has anything to show: a count, a claim's result, or "Check Again".
    var isShown: Bool { countText != nil || resultText != nil || recheck != nil }

    init(account: AccountSnapshot, count: Int?, now: Date, timeZone: TimeZone) {
        let list = account.resetCreditList
        countText = count.map(Self.countText)
        canExpand = (count ?? 0) >= 1
        self.count = count
        chipText = Self.chipName(count: count)
        accessibilityLabel = Self.spokenName(count: count)
        let claiming = list.claimingID
        // No row is used while the list is read again (after a claim too) or a
        // claim has no known result.
        let hold: PanelResetCreditRow.Hold? = list.unconfirmed != nil ? .unconfirmed : list.isLoading || list.isReadingAfterClaim ? .loading : nil
        // What a dialog opened from the line claims: this owner (or, before the
        // owner is known, this login) and, for "Check Again", this request id.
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
            return localized("재설정했어요", en: "Reset done")
        case .nothingToReset: return localized("지금은 재설정할 한도가 없어요", en: "Nothing to reset right now")
        case .noLongerAvailable: return localized("이 크레딧은 더는 쓸 수 없어요", en: "This credit can no longer be used")
        case .otherFirst: return localized("다른 크레딧을 먼저 써야 해요. 아무것도 쓰지 않았어요.", en: "Another credit must be used first. Nothing was used.")
        case .notNow: return localized("지금은 쓸 수 없어요. 잠시 뒤 다시 시도해 주세요.", en: "Can't use it right now. Try again shortly.")
        case .unknown: return localized("결과를 확인하지 못했어요. 다시 누르면 같은 요청으로 확인해요.", en: "Couldn't confirm the result. Press again to check the same request.")
        case .forbidden: return localized("이 로그인으로는 크레딧을 쓸 수 없어요. 다시 로그인해 주세요.", en: "This login can't use credits. Sign in again.")
        case .notSent: return localized("재설정하지 못했어요. 다시 시도해 주세요.", en: "Couldn't reset. Try again.")
        case .alreadySettled: return localized("이미 확인이 끝난 요청이에요. 아무것도 보내지 않았어요.", en: "This request was already settled. Nothing was sent.")
        case .pending: return localized("확인 중인 재설정이 있어요. 아무것도 보내지 않았어요.", en: "A reset is still being confirmed. Nothing was sent.")
        // The block's warning line says it, with "Sign In Again".
        case .loginExpired: return nil
        }
    }
}

/// A row of the popover: its number in a circle, the kind in bold over
/// "Until <expiry>", and on the right the time left until it expires.
public struct PanelResetCreditRow: Equatable, Sendable, Identifiable {
    public static var useTitle: String { localized("사용", en: "Use") }
    public static var claimingTitle: String { localized("재설정 중…", en: "Resetting…") }
    public static var unusableName: String { localized("지금은 쓸 수 없음", en: "Not usable now") }
    public static var unconfirmedName: String { localized("확인 중인 재설정이 있어요", en: "A reset is being confirmed") }

    /// Why every "Use" of the line is off for now.
    enum Hold {
        /// The list is being read again, or the reads after a claim are out;
        /// the rows may be gone once they are in.
        case loading
        /// A claim has no known result; only "Check Again" may send.
        case unconfirmed
    }

    /// The credit or grant id.
    public var id: String
    /// What "Reset" in this row's dialog claims (`UsageEngine.claimResetCredit`).
    public var target: ResetClaimTarget
    /// "Weekly reset", "Fable reset ×3".
    public var kindText: String
    /// "Until Dec 16, 13:59", "No expiry".
    public var expiryText: String
    /// "Weekly reset · Until Dec 16, 13:59".
    public var text: String
    /// When it expires; nil when it never does.
    public var expiresAt: Date?
    /// 1, 2, … down the popover, drawn in a circle.
    public var number = 0
    /// "3mo 6d", "8d 5h", "5h 20m"; blank when it never expires.
    public var timeLeftText = ""
    /// "1, Weekly reset, Until Dec 11, 07:00, 8 days 5 hours left".
    public var accessibilityLabel = ""
    /// The colour of its number's circle, from the time left until it expires
    /// (`ResetCreditStage`). Set with the time left, by `number`.
    public var level: UsageLevel = .green
    /// "Use", or "Resetting…" on the row whose claim is out.
    public var useTitle: String
    public var isUseEnabled: Bool
    /// The "Use" button's VoiceOver name.
    public var useAccessibilityName: String
    /// "Reset <account>'s limits now?"
    public var confirmTitle: String
    /// "This refills <limits> now. It can't be undone."
    public var confirmMessage: String

    init(item: ResetCreditItem, target: ResetClaimTarget, accountName: String, provider: Provider, claiming: String?, hold: Hold? = nil, timeZone: TimeZone) {
        id = item.id
        self.target = target
        kindText = Self.kindName(item.kind) + (item.count >= 2 ? " ×\(item.count)" : "")
        expiresAt = item.expiresAt
        expiryText = item.expiresAt.map { moment in
            let text = Self.localMoment(moment, timeZone: timeZone)
            return localized(text + "까지", en: "Until " + text)
        } ?? localized("만료 없음", en: "No expiry")
        text = kindText + " · " + expiryText
        if claiming == item.id {
            useTitle = Self.claimingTitle
            useAccessibilityName = Self.claimingTitle
        } else if hold == .unconfirmed {
            useTitle = Self.useTitle
            useAccessibilityName = Self.unconfirmedName
        } else {
            useTitle = Self.useTitle
            useAccessibilityName = item.isUsable ? localized(text + " " + Self.useTitle, en: Self.useTitle + " " + text) : Self.unusableName
        }
        isUseEnabled = claiming == nil && hold == nil && item.isUsable
        let refills = Self.refills(provider: provider, clears: item.clears)
        switch AppLanguage.current {
        case .korean:
            confirmTitle = accountName + "의 한도를 지금 재설정할까요?"
            confirmMessage = refills + "를 지금 채워요. 되돌릴 수 없어요."
        case .english:
            confirmTitle = "Reset " + accountName + "'s limits now?"
            confirmMessage = "This refills " + refills + " now. It can't be undone."
        }
    }

    mutating func number(_ number: Int, now: Date, timeZone: TimeZone) {
        self.number = number
        level = ResetCreditStage.level(expiresAt: expiresAt, now: now)
        var spoken = ["\(number)", kindText, expiryText]
        if let expiry = expiresAt {
            timeLeftText = Self.timeLeft(until: expiry, now: now, timeZone: timeZone)
            if Self.timeLeftCounts(until: expiry, now: now, timeZone: timeZone) == nil {
                spoken.append(localized("곧 만료", en: "expires soon"))
            } else {
                let left = Self.timeLeft(until: expiry, now: now, timeZone: timeZone, spoken: true)
                spoken.append(localized(left + " 남음", en: left + " left"))
            }
        }
        accessibilityLabel = spoken.joined(separator: ", ")
    }

    /// The two largest whole units left, rounded down, a zero second one
    /// dropped: "3mo 6d" from a month on, "8d 5h" from a day on, else
    /// "5h 20m"; "soon" under a minute. `spoken` spells English units out.
    static func timeLeft(until expiry: Date, now: Date, timeZone: TimeZone, spoken: Bool = false) -> String {
        guard let counts = timeLeftCounts(until: expiry, now: now, timeZone: timeZone) else { return localized("곧", en: "soon") }
        switch AppLanguage.current {
        case .korean:
            return counts.enumerated().filter { $0.offset == 0 || $0.element.0 != 0 }.map { _, part in
                let unit = switch part.1 {
                case .month: "개월"
                case .day: "일"
                case .hour: "시간"
                case .minute: "분"
                }
                return "\(part.0)\(unit)"
            }.joined(separator: " ")
        case .english:
            return ResetFormat.englishUnits(counts, spoken: spoken)
        }
    }

    /// The two units `timeLeft` writes; nil under a minute. Months are counted
    /// on the local calendar, so they are as long as the months they cross.
    static func timeLeftCounts(until expiry: Date, now: Date, timeZone: TimeZone) -> [(Int, ResetFormat.TimeUnit)]? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: now, to: expiry)
        let (months, days, hours, minutes) = (parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
        if months >= 1 { return [(months, .month), (days, .day)] }
        if days >= 1 { return [(days, .day), (hours, .hour)] }
        if hours >= 1 { return [(hours, .hour), (minutes, .minute)] }
        return minutes >= 1 ? [(minutes, .minute)] : nil
    }

    static func kindName(_ kind: ResetCreditKind) -> String {
        switch kind {
        case .session: localized("5시간 재설정", en: "5-hour reset")
        case .weekly: localized("주간 재설정", en: "Weekly reset")
        case .fable: localized("Fable 재설정", en: "Fable reset")
        case .full: localized("전체 재설정", en: "Full reset")
        }
    }

    /// Codex's credits fill every limit. Claude's grant fills what `clears`
    /// names; one name we do not know makes it "the usage limits".
    static func refills(provider: Provider, clears: [String]?) -> String {
        let session = localized("5시간", en: "5-hour")
        let weekly = localized("주간", en: "weekly")
        let named: [String]?
        if provider == .claude {
            let names = ["five_hour": session, "seven_day": weekly, "seven_day_overage_included": "Fable"]
            let clears = clears ?? []
            named = !clears.isEmpty && clears.allSatisfy({ names[$0] != nil })
                ? ["five_hour", "seven_day", "seven_day_overage_included"].filter(clears.contains).compactMap { names[$0] }
                : nil
        } else {
            named = [session, weekly]
        }
        guard let named else { return localized("사용 한도", en: "the usage limits") }
        switch AppLanguage.current {
        case .korean: return named.joined(separator: "·") + " 한도"
        case .english: return "the " + englishList(named) + (named.count == 1 ? " limit" : " limits")
        }
    }

    /// "A", "A and B", "A, B and C".
    static func englishList(_ items: [String]) -> String {
        guard let last = items.last, items.count >= 2 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    /// "Dec 11, 07:00" in the local zone; "12월 11일 07:00" in Korean.
    static func localMoment(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        switch AppLanguage.current {
        case .korean: return "\(parts.month ?? 0)월 \(parts.day ?? 0)일 " + time
        case .english: return ResetFormat.monthName(parts.month ?? 1) + " \(parts.day ?? 0), " + time
        }
    }
}
