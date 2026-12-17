import Foundation

/// "Share Codex login" in the general section (ADR 0006): a switch under
/// "iCloud Sync", the key buttons while it is on, and a line on how it stands.
/// The fingerprints go to iCloud Drive with "iCloud Sync" alone; this switch
/// adds the key that seals and takes logins.
public struct SettingsLoginSync: Equatable, Sendable {
    public static var title: String { localized("Codex 로그인 공유", en: "Share Codex login") }
    public static var explainText: String {
        localized(
            "같은 Codex 로그인을 쓰는 Mac끼리 갱신된 로그인을 주고받아 토큰이 폐기되지 않게 해요. 다른 Mac이 뒤처진 동안만 로그인을 이 키로 암호화해 iCloud에 올리고, 키는 iCloud에 올리지 않아요.",
            en: "Macs using the same Codex login pass renewed logins to each other so tokens aren't revoked. Only while another Mac is behind is the login encrypted with this key and uploaded to iCloud; the key itself is never uploaded."
        )
    }
    public static var makeKeyTitle: String { localized("새 키 만들기", en: "Make New Key") }
    public static var copyKeyTitle: String { localized("키 복사", en: "Copy Key") }
    public static var pasteKeyTitle: String { localized("붙여넣은 키 쓰기", en: "Use Pasted Key") }
    /// Names `pasteKeyTitle`, the button the other Mac needs.
    public static var keyCopiedText: String {
        localized("키를 복사했어요. 다른 Mac에서 '\(pasteKeyTitle)'를 눌러요.", en: "Key copied. On the other Mac, click '\(pasteKeyTitle)'.")
    }
    public static var keyPastedText: String { localized("키를 바꿨어요.", en: "Key changed.") }
    public static var notAKeyText: String {
        localized("클립보드에 키가 없어요. 'AUB1-'로 시작하는 키 전체를 복사해 주세요.", en: "No key on the clipboard. Copy the whole key starting with 'AUB1-'.")
    }

    public var isOn: Bool
    /// "Make New Key" is offered only while this Mac has no key: a new key on a
    /// Mac that has one would part it from the Macs that share it.
    public var hasKey: Bool
    public var note: String?
    public var isWarning: Bool

    init(isOn: Bool, macTotals: Bool, state: LoginSyncState?) {
        self.isOn = isOn
        hasKey = false
        isWarning = false
        guard isOn else {
            note = nil
            return
        }
        guard macTotals else {
            note = localized("\(PanelMacTotalsLine.title)를 켜야 동작해요.", en: "Works only with \(PanelMacTotalsLine.title) on.")
            isWarning = true
            return
        }
        isWarning = true
        hasKey = true
        // A key this Mac cannot use says so first: without it no login is
        // exchanged, however the pass went.
        switch state?.key {
        case .missing?:
            hasKey = false
            note = localized("키가 없어요. 첫 Mac이면 새 키를 만들고, 다른 Mac이면 그 Mac에서 복사한 키를 붙여넣어요.", en: "No key yet. On the first Mac, make a new key; on any other, paste the key copied from that Mac.")
        case .unreadable?:
            hasKey = false
            note = localized("키 파일을 읽지 못했어요. 다른 Mac에서 키를 복사해 다시 붙여넣어요.", en: "Couldn't read the key file. Copy the key on another Mac and paste it again.")
        case .ready?, .off?, nil:
            note = Self.passNote(state, isWarning: &isWarning)
        }
        if state?.writeFailed == true {
            note = [note, localized("이 Mac 기록을 올리지 못했어요.", en: "Couldn't upload this Mac's record.")].compactMap { $0 }.joined(separator: " ")
            isWarning = true
        }
    }

    private static func passNote(_ state: LoginSyncState?, isWarning: inout Bool) -> String {
        switch state?.status ?? .checking {
        case .checking:
            isWarning = false
            return localized("iCloud Drive를 확인하는 중…", en: "Checking iCloud Drive…")
        case .ready:
            let others = state?.others ?? []
            let otherKeys = state?.otherKeys ?? []
            if !otherKeys.isEmpty {
                let macs = otherKeys.joined(separator: ", ")
                return localized("키가 다른 Mac: \(macs). 같은 키를 붙여넣어야 로그인을 주고받아요.", en: "Macs with a different key: \(macs). Paste the same key to exchange logins.")
            } else if others.isEmpty {
                isWarning = false
                return localized("아직 같은 키를 쓰는 다른 Mac이 없어요.", en: "No other Mac uses this key yet.")
            } else {
                isWarning = false
                return localized("같은 키를 쓰는 다른 Mac \(others.count)대와 연결돼 있어요.", en: "Connected to \(otherMacs(others.count)) using this key.")
            }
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

/// The Login Sync part of a Codex Account's screen: with "Share Codex login"
/// on, or with another Mac found holding the login without it.
public struct SettingsAccountLoginSync: Equatable, Sendable {
    public static var sectionTitle: String { localized("다른 Mac", en: "Other Macs") }
    public static var receivesTitle: String { localized("다른 Mac에서 로그인 받기", en: "Receive login from other Macs") }
    public static var receivesHelp: String {
        localized(
            "켜면 이 Mac은 로그인을 미리 갱신하지 않고 다른 Mac이 갱신한 것을 받아요. 그 Mac이 꺼져 있어 갱신하지 못하면 만료 2일 전에 직접 갱신해요.",
            en: "When on, this Mac doesn't renew the login early and takes the one another Mac renewed. If that Mac is off and can't renew it, this Mac renews it 2 days before it expires."
        )
    }

    public var receives: Bool
    /// "Receive login from other Macs" is shown: only with "Share Codex login" on.
    public var offersReceives: Bool
    public var receivesSwitchName: String
    public var status: String?
    public var isWarning: Bool

    /// `usesKey`: this Mac seals and takes logins with its key. `takeBy`: when
    /// Codex here renews this login on its own, presenting a spent token if
    /// this Mac is behind by then; nil when not known.
    init(standing: LoginSyncStanding?, receives: Bool, spokenName: String, offersReceives: Bool = true,
         usesKey: Bool = true, takeBy: Date? = nil, timeZone: TimeZone = .current) {
        self.receives = receives
        self.offersReceives = offersReceives
        receivesSwitchName = localized(spokenName + " " + Self.receivesTitle, en: Self.receivesTitle + " for " + spokenName)
        isWarning = false
        switch standing {
        case nil:
            status = nil
        case .alone:
            status = localized("다른 Mac에 같은 로그인이 없어요.", en: "No other Mac has this login.")
        case .shared(let macs, _) where !usesKey:
            status = Self.sharedWithoutKey(macs)
            isWarning = true
        case .shared(let macs, 0):
            status = localized("다른 Mac \(macs.count)대와 같은 로그인을 쓰고 있어요.", en: "Sharing this login with \(otherMacs(macs.count)).")
        case .shared(_, let behind):
            status = localized("다른 Mac \(behind)대가 새 로그인을 가져가길 기다리고 있어요.", en: "Waiting for \(otherMacs(behind)) to take the new login.")
        case .behind(_, let name) where !usesKey:
            status = Self.behindWithoutKey(name, takeBy: takeBy, timeZone: timeZone)
            isWarning = true
        case .behind(_, let name):
            status = localized("\(name)에서 갱신한 로그인을 아직 받지 못했어요. 그때까지 이 Mac은 로그인을 갱신하지 않아요.", en: "Haven't received the login \(name) renewed yet. Until then this Mac won't renew it.")
            isWarning = true
        case .split:
            status = localized("다른 Mac과 로그인이 갈라졌어요. 한 Mac에서 codex login을 하고 auth.json을 다른 Mac에 다시 복사해 주세요.", en: "Logins on the Macs have diverged. Run codex login on one Mac and copy auth.json to the others again.")
            isWarning = true
        }
    }

    /// Another Mac holds this login and this Mac has no key to hand a renewed
    /// one over with. One Mac is named; several are counted.
    static func sharedWithoutKey(_ macs: [String]) -> String {
        let title = SettingsLoginSync.title
        if macs.count == 1, let name = macs.first {
            return localized(
                "\(name)에도 이 로그인이 있어요. 설정의 \"\(title)\"를 켜 두지 않으면 한 Mac이 갱신할 때 다른 Mac의 로그인이 끊길 수 있어요.",
                en: "\(name) has this login too. Unless \"\(title)\" is on in Settings, one Mac renewing it can end the login on the other."
            )
        }
        return localized(
            "다른 Mac \(macs.count)대에도 이 로그인이 있어요. 설정의 \"\(title)\"를 켜 두지 않으면 한 Mac이 갱신할 때 다른 Mac의 로그인이 끊길 수 있어요.",
            en: "\(otherMacs(macs.count)) have this login too. Unless \"\(title)\" is on in Settings, one Mac renewing it can end the login on the others."
        )
    }

    /// Another Mac renewed this login and this Mac has no key to take it with.
    /// Korean names the Mac with 에서, which reads right after any name.
    static func behindWithoutKey(_ name: String, takeBy: Date?, timeZone: TimeZone) -> String {
        let title = SettingsLoginSync.title
        let take = localized(
            "\(name)에서 이 로그인을 갱신했어요. 설정의 \"\(title)\"를 켜고 같은 키를 넣어야 받을 수 있어요.",
            en: "\(name) renewed this login. Turn on \"\(title)\" in Settings and use the same key to take it."
        )
        guard let takeBy else {
            return take + localized(" 만료 전에 받지 못하면 로그인이 끊길 수 있어요.", en: " If it isn't taken before it expires, the login can end.")
        }
        let moment = PanelResetCreditRow.localMoment(takeBy, timeZone: timeZone)
        return take + localized(" \(moment)까지 받지 못하면 로그인이 끊길 수 있어요.", en: " If it isn't taken by \(moment), the login can end.")
    }
}
