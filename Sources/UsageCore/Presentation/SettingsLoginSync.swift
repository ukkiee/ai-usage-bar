import Foundation

/// "Codex 로그인 사본" in the general section, under "iCloud Sync" and its Macs
/// (ADR 0011): shown where Sync matters and only one Mac needs to act. The
/// consent is each login's own (by Login Identity), the button one for them
/// all. While a login another Mac holds too is not on, the block offers
/// "Sync", which turns on every such login; pressing it on one Mac is the
/// consent for every Mac holding those logins, which follow it, and the block
/// goes away there. Once every such login is on, the Mac it was pressed on
/// keeps the block, with a line on how it stands and "Stop Syncing", which
/// turns off every login on; once that Mac's file is gone, every Mac does.
/// The fingerprints go to iCloud Drive with "iCloud Sync" alone.
public struct SettingsLoginSync: Equatable, Sendable {
    public static var title: String { localized("Codex 로그인 사본", en: "Codex Login Copies") }
    public static var notSavedText: String { localized("설정을 저장하지 못했어요.", en: "Couldn't save the setting.") }
    /// Under the block whenever it shows: a copy no app watches renews on its own.
    public static var footer: String {
        localized(
            "이 앱이 없는 기기의 사본은 지킬 수 없어요. 그 기기에서는 auth.json을 치워 주세요.",
            en: "A copy on a device without this app can't be protected. Remove auth.json there."
        )
    }

    public enum SyncButton: Equatable, Sendable {
        case sync, stopSyncing

        public var title: String {
            switch self {
            case .sync: localized("동기화하기", en: "Sync")
            case .stopSyncing: localized("동기화 끄기", en: "Stop Syncing")
            }
        }

        /// What `AppSettings.codexLoginSync` becomes when it is pressed.
        public var turnsOn: Bool { self == .sync }
    }

    public enum Stage: Equatable, Sendable {
        /// Another Mac holds a login of this one, and no Mac turned Sync on.
        case offer
        /// "Sync" was pressed on this Mac.
        case on
    }

    public struct Line: Equatable, Sendable, Hashable {
        public var text: String
        public var isWarning: Bool
    }

    /// nil: the block is not shown.
    public var stage: Stage?
    public var lines: [Line]
    public var button: SyncButton?
    /// The Login Identities `button` marks (`LoginSyncConsent.press`): for
    /// "Sync", every login here another Mac holds too; for "Stop Syncing",
    /// every login here that is on.
    public var targets: Set<String>

    public var isShown: Bool { stage != nil }

    /// `syncOn`: "Sync" was pressed on this Mac (`AppSettings.loginSyncOnHere`).
    /// `accounts` say whether another Mac holds a login of this Mac's
    /// (`AccountSnapshot.isSharedWithOtherMacs`). `spokenNames`, by Account id
    /// (`AccountSpokenName`), say whose auth.json a line asks to copy.
    init(macTotals: Bool, syncOn: Bool, state: LoginSyncState?, accounts: [AccountSnapshot], spokenNames: [String: String] = [:]) {
        stage = nil
        lines = []
        button = nil
        targets = []
        guard macTotals else { return }
        let logins = accounts.filter { $0.provider == .codex && !$0.isCopy && !$0.isCopyUnconfirmed }
        let on = logins.filter { Self.isOn($0, state: state, syncOn: syncOn) }
        let shared = logins.filter(\.isSharedWithOtherMacs)
        let off = shared.filter { !Self.isOn($0, state: state, syncOn: syncOn) }
        if let state, !off.isEmpty {
            // One login another Mac holds is not on: "Sync" stays, whatever
            // the others are, and the line says which are not on.
            stage = .offer
            button = .sync
            targets = Set(shared.compactMap(\.loginIdentity))
            if on.isEmpty {
                lines = [Line(text: Self.sameLogin(state.peers.map(\.name)), isWarning: false)]
            } else {
                lines = [Line(text: Self.notSyncedYet(off.map { spokenNames[$0.id] ?? $0.name }), isWarning: false)]
                lines += Self.reachLines(state, accounts: accounts, spokenNames: spokenNames)
            }
        } else if state == nil ? syncOn : !on.isEmpty {
            // Pressed on another Mac that is still there: that Mac has the block.
            guard syncOn || (state?.pressedOn.isEmpty ?? true) else { return }
            stage = .on
            button = .stopSyncing
            targets = Set(on.compactMap(\.loginIdentity))
            var isWarning = true
            lines = [Line(text: Self.passNote(state, isWarning: &isWarning), isWarning: isWarning)]
            lines += Self.reachLines(state, accounts: accounts, spokenNames: spokenNames)
        } else {
            return
        }
        if state?.writeFailed == true {
            lines.append(Line(text: localized("이 Mac 기록을 올리지 못했어요.", en: "Couldn't upload this Mac's record."), isWarning: true))
        }
    }

    /// Sync is on for `account`'s login (`LoginSyncState.consents`); before the
    /// first pass, as pressed here.
    static func isOn(_ account: AccountSnapshot, state: LoginSyncState?, syncOn: Bool) -> Bool {
        guard let state else { return syncOn }
        return account.loginIdentity.flatMap { state.consents[$0]?.on } ?? false
    }

    /// The Macs to update and to copy a login to, for every login on.
    private static func reachLines(_ state: LoginSyncState?, accounts: [AccountSnapshot], spokenNames: [String: String]) -> [Line] {
        var lines: [Line] = []
        let outdated = state?.peers.filter { !$0.knowsChain }.map(\.name) ?? []
        if !outdated.isEmpty { lines.append(Line(text: Self.updateApp(outdated), isWarning: true)) }
        // Each Codex login is mended by its own auth.json: this block is
        // for every Account, so each line names the one it speaks of.
        for account in accounts {
            guard let unreachable = state?.logins[account.id]?.cannotReach, !unreachable.isEmpty else { continue }
            lines.append(Line(text: Self.copyAgainThere(unreachable, account: spokenNames[account.id] ?? account.name), isWarning: true))
        }
        return lines
    }

    /// Some logins are on and `accounts`, which other Macs hold too, are not.
    static func notSyncedYet(_ accounts: [String]) -> String {
        let names = accounts.joined(separator: ", ")
        return localized(
            "\(names) 계정은 아직 동기화하지 않아요. 동기화하면 로그인이 끊기지 않아요.",
            en: accounts.count == 1 ? "\(names) isn't synced yet. Sync to keep its login from ending."
                : "\(names) aren't synced yet. Sync to keep their logins from ending."
        )
    }

    /// One Mac is named; several are counted, as on an Account's screen.
    static func sameLogin(_ macs: [String]) -> String {
        let keep = localized(" 동기화하면 로그인이 끊기지 않아요.", en: " Sync to keep it from ending.")
        if macs.count >= 2 {
            return localized("다른 Mac \(macs.count)대에도 같은 로그인이 있어요.", en: "\(otherMacs(macs.count)) have the same login.") + keep
        }
        // Where the login stands is known before the Mac holding it is named (a split).
        let name = macs.first
        return localized("\(name ?? "다른 Mac")에도 같은 로그인이 있어요.", en: "\(name ?? "Another Mac") has the same login.") + keep
    }

    /// Macs holding the login with an app from before token-keyed Login Sync:
    /// they can neither take a login renewed here nor hand one over, so
    /// nothing is renewed early until they are updated.
    static func updateApp(_ macs: [String]) -> String {
        let names = macs.joined(separator: ", ")
        return localized(
            "\(names)의 앱을 업데이트해 주세요. 그때까지 로그인을 미리 갱신하지 않아요.",
            en: "Update the app on \(names). Until then the login isn't renewed early."
        )
    }

    /// Macs behind that this Mac holds no key for: their token is spent and no
    /// sealed login reaches them. Only a Mac that hands its login on names
    /// them, so this Mac's auth.json is the newest and copying it mends them.
    /// `account`: the Account whose login it is, named where the screen does
    /// not say; another Account's auth.json copied there would replace that
    /// Mac's login with a different one.
    static func copyAgainThere(_ macs: [String], account: String? = nil) -> String {
        let names = macs.joined(separator: ", ")
        guard let account else {
            return localized(
                "\(names)에는 로그인을 넘겨줄 수 없어요. 이 Mac의 auth.json을 그 Mac에 다시 복사해 주세요.",
                en: "Can't hand the login to \(names). Copy this Mac's auth.json there again."
            )
        }
        return localized(
            "\(names)에는 \(account) 계정의 로그인을 넘겨줄 수 없어요. 이 Mac에 있는 \(account) 계정의 auth.json을 그 Mac에 다시 복사해 주세요.",
            en: "Can't hand the \(account) login to \(names). Copy \(account)'s auth.json from this Mac there again."
        )
    }

    private static func passNote(_ state: LoginSyncState?, isWarning: inout Bool) -> String {
        let syncing = localized("동기화하고 있어요.", en: "Syncing.")
        guard let state else {
            isWarning = false
            return syncing
        }
        switch state.status {
        case .checking:
            isWarning = false
            return localized("iCloud Drive를 확인하는 중…", en: "Checking iCloud Drive…")
        case .ready:
            isWarning = false
            return syncing
        case .iCloudDriveOff:
            return localized("이 Mac에서 iCloud Drive가 꺼져 있어요.", en: "iCloud Drive is off on this Mac.")
        case .accessDenied:
            return localized("iCloud Drive 접근이 거부됐어요.", en: "iCloud Drive access was denied.")
        case .noMacID:
            return localized("이 Mac을 알아보지 못해 로그인을 주고받지 않아요.", en: "Couldn't identify this Mac, so logins aren't exchanged.")
        case .failed:
            return localized("iCloud Drive를 읽지 못했어요. 다음 새로 고침 때 다시 해요.", en: "Couldn't read iCloud Drive. Will retry at the next refresh.")
        }
    }
}

/// "1 other Mac", "2 other Macs".
private func otherMacs(_ count: Int) -> String {
    count == 1 ? "1 other Mac" : "\(count) other Macs"
}

/// The Login Sync part of a Codex Account's screen: with Sync on, here or from
/// another Mac, or with another Mac found holding the login without it.
public struct SettingsAccountLoginSync: Equatable, Sendable {
    public static var sectionTitle: String { localized("다른 Mac", en: "Other Macs") }

    public var status: String?
    public var isWarning: Bool

    /// `synced`: Sync is on, pressed here or on another Mac. `outdated`: Macs
    /// holding it whose app is from before token-keyed Login Sync.
    /// `cannotReach`: Macs behind that no sealed login reaches. `takeBy`: when
    /// Codex here renews this login on its own, presenting a spent token if
    /// this Mac is behind by then; nil when not known.
    init(standing: LoginSyncStanding?, synced: Bool, outdated: [String] = [], cannotReach: [String] = [], takeBy: Date? = nil, timeZone: TimeZone = .current) {
        isWarning = false
        switch standing {
        case nil:
            status = nil
        case .alone:
            status = localized("다른 Mac에 같은 로그인이 없어요.", en: "No other Mac has this login.")
        case .shared(let macs, _) where !synced:
            status = Self.sharedWithoutSync(macs)
            isWarning = true
        case .shared where !outdated.isEmpty:
            status = SettingsLoginSync.updateApp(outdated)
            isWarning = true
        case .shared where !cannotReach.isEmpty:
            status = SettingsLoginSync.copyAgainThere(cannotReach)
            isWarning = true
        case .shared(let macs, 0):
            status = localized("다른 Mac \(macs.count)대와 동기화하고 있어요.", en: "Syncing with \(otherMacs(macs.count)).")
        case .shared(_, let behind):
            status = localized("다른 Mac \(behind)대가 새 로그인을 가져가길 기다리고 있어요.", en: "Waiting for \(otherMacs(behind)) to take the new login.")
        case .behind(_, let name) where !synced:
            status = Self.behindWithoutSync(name, takeBy: takeBy, timeZone: timeZone)
            isWarning = true
        case .behind(_, let name):
            status = localized("\(name)에서 갱신한 로그인을 아직 받지 못했어요. 그때까지 이 Mac은 로그인을 갱신하지 않아요.", en: "Haven't received the login \(name) renewed yet. Until then this Mac won't renew it.")
            isWarning = true
        case .rewound:
            // No Mac in the files is ahead (that would be .behind), so no Mac can
            // be named: the newer login is wherever the user copied it from, if
            // anywhere.
            status = localized("이 Mac의 로그인이 예전 것으로 돌아갔어요. 새 로그인이 있는 Mac의 auth.json을 이 Mac에 다시 복사해 주세요. 그런 Mac이 없으면 codex login을 다시 해 주세요.",
                               en: "This Mac's login went back to an old one. Copy auth.json here again from a Mac with the newer login, or run codex login again if none has it.")
            isWarning = true
        case .split:
            status = localized("다른 Mac과 로그인이 갈라졌어요. 한 Mac에서 codex login을 하고 auth.json을 다른 Mac에 다시 복사해 주세요.", en: "Logins on the Macs have diverged. Run codex login on one Mac and copy auth.json to the others again.")
            isWarning = true
        }
    }

    /// Another Mac holds this login and Sync is off. One Mac is named; several are counted.
    static func sharedWithoutSync(_ macs: [String]) -> String {
        let sync = localized(" 설정에서 동기화해 주세요.", en: " Turn on Sync in Settings.")
        if macs.count == 1, let name = macs.first {
            return localized("\(name)에도 이 로그인이 있어요.", en: "\(name) has this login too.") + sync
        }
        return localized("다른 Mac \(macs.count)대에도 이 로그인이 있어요.", en: "\(otherMacs(macs.count)) have this login too.") + sync
    }

    /// Another Mac renewed this login and Sync is off, so it is not taken.
    /// Korean names the Mac with 에서, which reads right after any name.
    static func behindWithoutSync(_ name: String, takeBy: Date?, timeZone: TimeZone) -> String {
        let take = localized(
            "\(name)에서 갱신한 로그인을 받으려면 설정에서 동기화해 주세요.",
            en: "To take the login \(name) renewed, turn on Sync in Settings."
        )
        guard let takeBy else {
            return take + localized(" 만료 전에 받지 못하면 로그인이 끊길 수 있어요.", en: " If it isn't taken before it expires, the login can end.")
        }
        let moment = PanelResetCreditRow.localMoment(takeBy, timeZone: timeZone)
        return take + localized(" \(moment)까지 받지 못하면 로그인이 끊길 수 있어요.", en: " If it isn't taken by \(moment), the login can end.")
    }
}
