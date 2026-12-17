import Foundation

/// "Codex 로그인 사본" in the general section, under "iCloud Sync" and its Macs
/// (ADR 0010): shown only where a key matters, with the key buttons and a line
/// on how it stands. Putting a key in is the consent to pass logins through
/// iCloud Drive, sealed; the fingerprints go there with "iCloud Sync" alone.
public struct SettingsLoginSync: Equatable, Sendable {
    public static var title: String { localized("Codex 로그인 사본", en: "Codex Login Copies") }
    public static var keyCopiedText: String {
        localized("키를 복사했어요. 다른 Mac에서 '\(KeyButton.pasteKey.title)'를 눌러요.", en: "Key copied. On the other Mac, click '\(KeyButton.pasteKey.title)'.")
    }
    public static var keyPastedText: String { localized("키를 바꿨어요.", en: "Key changed.") }
    public static var notAKeyText: String {
        localized("클립보드에 키가 없어요. 'AUB1-'로 시작하는 키 전체를 복사해 주세요.", en: "No key on the clipboard. Copy the whole key starting with 'AUB1-'.")
    }
    public static var keyNotSavedText: String { localized("키를 저장하지 못했어요.", en: "Couldn't save the key.") }
    public static var keyNotRemovedText: String { localized("키를 지우지 못했어요.", en: "Couldn't remove the key.") }
    /// The card "Remove Key" asks on: a key removed comes back only from another Mac.
    public static var removeConfirmText: String {
        localized(
            "이 Mac의 키를 지우면 로그인을 더는 주고받지 않아요. 다시 쓰려면 다른 Mac에서 키를 복사해 붙여넣어야 해요.",
            en: "Once this Mac's key is removed, logins are no longer passed between Macs. To use it again, copy the key on another Mac and paste it here."
        )
    }
    public static var cancelTitle: String { localized("취소", en: "Cancel") }
    /// Under the block whenever it shows: a copy no app watches renews on its own.
    public static var footer: String {
        localized(
            "이 앱이 없는 기기(Linux 서버 등)에 복사한 로그인은 지키지 못해요. 그 기기에서는 auth.json을 다른 이름으로 옮긴 뒤 codex login으로 따로 로그인해 주세요.",
            en: "A login copied to a device without this app (a Linux server, say) can't be protected. There, rename auth.json, then sign in separately with codex login."
        )
    }

    public enum KeyButton: Equatable, Sendable, Identifiable {
        case makeKey, pasteKey, copyKey, useKeptKey, removeKey

        public var id: Self { self }

        public var title: String {
            switch self {
            case .makeKey: localized("새 키 만들기", en: "Make New Key")
            case .pasteKey: localized("붙여넣은 키 쓰기", en: "Use Pasted Key")
            case .copyKey: localized("키 복사", en: "Copy Key")
            case .useKeptKey: localized("이 키 쓰기", en: "Use This Key")
            case .removeKey: localized("키 지우기", en: "Remove Key")
            }
        }
    }

    public enum Stage: Equatable, Sendable {
        /// No key in use or left, and no other Mac holding the login has one.
        case noKey
        /// No key in use or left, and another Mac holding the login has one.
        case keyOnOtherMac
        case inUse
        /// Put in, but the key file does not read.
        case keyUnreadable
        /// Not put in, and a key file is left from before.
        case keyLeft
    }

    public struct Line: Equatable, Sendable, Hashable {
        public var text: String
        public var isWarning: Bool
    }

    /// nil: the block is not shown.
    public var stage: Stage?
    public var lines: [Line]
    public var buttons: [KeyButton]
    /// Offered after `buttons`, drawn quieter: "Make New Key" while another
    /// Mac has a key. A new key would part this Mac from it, but that Mac's
    /// file stays for up to `LoginSyncKeeper.forgottenAfter` after it is gone,
    /// and without this button a user who cannot reach it could not start over.
    public var quietButton: KeyButton?

    public var isShown: Bool { stage != nil }

    /// `state` decides it alone where it can: the engine sets its key from the
    /// consent and the key file. `accounts` say whether another Mac holds a
    /// login of this Mac's (`AccountSnapshot.isSharedWithOtherMacs`).
    init(macTotals: Bool, state: LoginSyncState?, accounts: [AccountSnapshot]) {
        stage = nil
        lines = []
        buttons = []
        quietButton = nil
        guard macTotals, let state else { return }
        switch state.key {
        case .ready:
            stage = .inUse
            buttons = [.copyKey, .removeKey]
            var isWarning = true
            lines = [Line(text: Self.passNote(state, isWarning: &isWarning), isWarning: isWarning)]
            let keyless = state.peers.filter { !$0.hasKey }.map(\.name)
            if !keyless.isEmpty { lines.append(Line(text: Self.noKeyYet(keyless), isWarning: true)) }
        case .unreadable:
            stage = .keyUnreadable
            buttons = [.pasteKey, .removeKey]
            lines = [Line(text: localized("키 파일을 읽지 못했어요. 다른 Mac에서 키를 복사해 다시 붙여넣어요.",
                                          en: "Couldn't read the key file. Copy the key on another Mac and paste it again."), isWarning: true)]
        case .unused:
            stage = .keyLeft
            buttons = [.useKeptKey, .removeKey]
            lines = [Line(text: localized("이 Mac에 예전에 쓰던 키가 있어요. 쓰면 로그인을 암호화해 iCloud로 주고받아요.",
                                          en: "This Mac has a key from before. Using it passes logins through iCloud, encrypted."), isWarning: false)]
        case .off, .missing:
            guard accounts.contains(where: { $0.provider == .codex && !$0.isCopy && !$0.isCopyUnconfirmed && $0.isSharedWithOtherMacs }) else { return }
            let keyed = state.peers.filter(\.hasKey).map(\.name)
            if keyed.isEmpty {
                stage = .noKey
                buttons = [.makeKey, .pasteKey]
                lines = [Line(text: Self.sameLogin(state.peers.map(\.name)), isWarning: false)]
            } else {
                stage = .keyOnOtherMac
                buttons = [.pasteKey]
                quietButton = .makeKey
                lines = [Line(text: Self.copyFrom(keyed), isWarning: false)]
            }
        }
        if state.writeFailed {
            lines.append(Line(text: localized("이 Mac 기록을 올리지 못했어요.", en: "Couldn't upload this Mac's record."), isWarning: true))
        }
    }

    /// One Mac is named; several are counted, as on an Account's screen.
    static func sameLogin(_ macs: [String]) -> String {
        if macs.count >= 2 {
            return localized(
                "다른 Mac \(macs.count)대에도 같은 Codex 로그인이 있어요. 모든 Mac에 같은 키를 넣으면 갱신한 로그인을 암호화해 iCloud로 주고받아요. 키가 없으면 한 Mac이 갱신할 때 다른 Mac의 로그인이 끊길 수 있어요.",
                en: "\(otherMacs(macs.count)) have the same Codex login. Put the same key on every Mac to pass renewed logins through iCloud, encrypted. Without it, one Mac renewing can end the login on the others."
            )
        }
        // Where the login stands is known before the Mac holding it is named (a split).
        let name = macs.first
        return localized(
            "\(name ?? "다른 Mac")에도 같은 Codex 로그인이 있어요. 두 Mac에 같은 키를 넣으면 갱신한 로그인을 암호화해 iCloud로 주고받아요. 키가 없으면 한 Mac이 갱신할 때 다른 Mac의 로그인이 끊길 수 있어요.",
            en: "\(name ?? "Another Mac") has the same Codex login. Put the same key on both Macs to pass renewed logins through iCloud, encrypted. Without it, one Mac renewing can end the login on the other."
        )
    }

    /// The Macs to copy the key from, by name: any one of them has it.
    static func copyFrom(_ macs: [String]) -> String {
        let copy = KeyButton.copyKey.title
        let paste = KeyButton.pasteKey.title
        let ko = macs.count == 1 ? macs[0] : macs.joined(separator: ", ") + " 가운데 한 Mac"
        let en = macs.count == 1 ? macs[0] : "one of " + macs.joined(separator: ", ")
        return localized(
            "\(ko)에서 \"\(copy)\"를 누르고, 여기서 \"\(paste)\"를 눌러 주세요. 같은 키를 넣어야 그 Mac이 갱신한 로그인을 받을 수 있어요.",
            en: "On \(en), click \"\(copy)\", then click \"\(paste)\" here. This Mac needs the same key to take the login that Mac renews."
        )
    }

    /// Macs holding the login with no key: this Mac renews nothing early for them.
    static func noKeyYet(_ macs: [String]) -> String {
        let paste = KeyButton.pasteKey.title
        let names = macs.joined(separator: ", ")
        if macs.count == 1 {
            return localized(
                "\(names)에는 아직 키가 없어요. 그 Mac에서 \"\(paste)\"를 누를 때까지 미리 갱신하지 않아요.",
                en: "\(names) has no key yet. Nothing is renewed early until \"\(paste)\" is clicked there."
            )
        }
        return localized(
            "\(names)에는 아직 키가 없어요. 각 Mac에서 \"\(paste)\"를 누를 때까지 미리 갱신하지 않아요.",
            en: "\(names) have no key yet. Nothing is renewed early until \"\(paste)\" is clicked on each."
        )
    }

    private static func passNote(_ state: LoginSyncState, isWarning: inout Bool) -> String {
        switch state.status {
        case .checking:
            isWarning = false
            return localized("iCloud Drive를 확인하는 중…", en: "Checking iCloud Drive…")
        case .ready:
            if !state.otherKeys.isEmpty {
                let macs = state.otherKeys.joined(separator: ", ")
                return localized("키가 다른 Mac: \(macs). 같은 키를 붙여넣어야 로그인을 주고받아요.", en: "Macs with a different key: \(macs). Paste the same key to exchange logins.")
            } else if state.sameKey == 0 {
                isWarning = false
                return localized("아직 같은 키를 쓰는 다른 Mac이 없어요.", en: "No other Mac uses this key yet.")
            } else {
                isWarning = false
                return localized("같은 키를 쓰는 다른 Mac \(state.sameKey)대와 연결돼 있어요.", en: "Connected to \(otherMacs(state.sameKey)) using this key.")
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

/// The Login Sync part of a Codex Account's screen: with a key put in, or with
/// another Mac found holding the login without one.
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
    /// "Receive login from other Macs" is shown: only with a key put in.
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
        if macs.count == 1, let name = macs.first {
            return localized(
                "\(name)에도 이 로그인이 있어요. 설정에서 같은 키를 넣어 두지 않으면 한 Mac이 갱신할 때 다른 Mac의 로그인이 끊길 수 있어요.",
                en: "\(name) has this login too. Unless both Macs have the same key (Settings), one Mac renewing it can end the login on the other."
            )
        }
        return localized(
            "다른 Mac \(macs.count)대에도 이 로그인이 있어요. 설정에서 같은 키를 넣어 두지 않으면 한 Mac이 갱신할 때 다른 Mac의 로그인이 끊길 수 있어요.",
            en: "\(otherMacs(macs.count)) have this login too. Unless every Mac has the same key (Settings), one Mac renewing it can end the login on the others."
        )
    }

    /// Another Mac renewed this login and this Mac has no key to take it with.
    /// Korean names the Mac with 에서, which reads right after any name.
    static func behindWithoutKey(_ name: String, takeBy: Date?, timeZone: TimeZone) -> String {
        let take = localized(
            "\(name)에서 이 로그인을 갱신했어요. 설정에서 같은 키를 넣어야 받을 수 있어요.",
            en: "\(name) renewed this login. Use the same key (Settings) to take it."
        )
        guard let takeBy else {
            return take + localized(" 만료 전에 받지 못하면 로그인이 끊길 수 있어요.", en: " If it isn't taken before it expires, the login can end.")
        }
        let moment = PanelResetCreditRow.localMoment(takeBy, timeZone: timeZone)
        return take + localized(" \(moment)까지 받지 못하면 로그인이 끊길 수 있어요.", en: " If it isn't taken by \(moment), the login can end.")
    }
}
