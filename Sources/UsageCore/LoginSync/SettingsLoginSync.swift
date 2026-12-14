import Foundation

/// "Codex 로그인 공유" in the general section (ADR 0006): a switch under
/// "iCloud 동기화", the key buttons while it is on, and a line on how it stands.
public struct SettingsLoginSync: Equatable, Sendable {
    public static let title = "Codex 로그인 공유"
    public static let explainText = "같은 Codex 로그인을 쓰는 Mac끼리 갱신된 로그인을 주고받아 토큰이 폐기되지 않게 해요. 다른 Mac이 뒤처진 동안만 로그인을 이 키로 암호화해 iCloud에 올리고, 키는 iCloud에 올리지 않아요."
    public static let makeKeyTitle = "새 키 만들기"
    public static let copyKeyTitle = "키 복사"
    public static let pasteKeyTitle = "붙여넣은 키 쓰기"
    public static let keyCopiedText = "키를 복사했어요. 다른 Mac에서 '붙여넣은 키 쓰기'를 눌러요."
    public static let keyPastedText = "키를 바꿨어요."
    public static let notAKeyText = "클립보드에 키가 없어요. 'AUB1-'로 시작하는 키 전체를 복사해 주세요."

    public var isOn: Bool
    /// "새 키 만들기" is offered only while this Mac has no key: a new key on a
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
            note = "iCloud 동기화를 켜야 동작해요."
            isWarning = true
            return
        }
        isWarning = true
        hasKey = true
        switch state?.status ?? .checking {
        case .checking:
            note = "iCloud Drive를 확인하는 중…"
            isWarning = false
        case .ready:
            let others = state?.others ?? []
            let otherKeys = state?.otherKeys ?? []
            if !otherKeys.isEmpty {
                note = "키가 다른 Mac: \(otherKeys.joined(separator: ", ")). 같은 키를 붙여넣어야 로그인을 주고받아요."
            } else if others.isEmpty {
                note = "아직 같은 키를 쓰는 다른 Mac이 없어요."
                isWarning = false
            } else {
                note = "같은 키를 쓰는 다른 Mac \(others.count)대와 연결돼 있어요."
                isWarning = false
            }
        case .noKey:
            hasKey = false
            note = "키가 없어요. 첫 Mac이면 새 키를 만들고, 다른 Mac이면 그 Mac에서 복사한 키를 붙여넣어요."
        case .keyUnreadable:
            hasKey = false
            note = "키 파일을 읽지 못했어요. 다른 Mac에서 키를 복사해 다시 붙여넣어요."
        case .iCloudDriveOff:
            note = "이 Mac에서 iCloud Drive가 꺼져 있어요."
        case .accessDenied:
            note = "iCloud Drive 접근이 거부됐어요."
        case .noMacID:
            note = "이 Mac을 알아보지 못해 로그인을 주고받지 않아요."
        case .failed:
            note = "iCloud Drive를 읽지 못했어요. 다음 새로 고침 때 다시 해요."
        }
        if state?.writeFailed == true {
            note = [note, "이 Mac 기록을 올리지 못했어요."].compactMap { $0 }.joined(separator: " ")
            isWarning = true
        }
    }
}

/// The Login Sync part of a Codex Account's screen, while Login Sync is at work.
public struct SettingsAccountLoginSync: Equatable, Sendable {
    public static let sectionTitle = "다른 Mac"
    public static let receivesTitle = "다른 Mac에서 로그인 받기"
    public static let receivesHelp = "켜면 이 Mac은 로그인을 미리 갱신하지 않고 다른 Mac이 갱신한 것을 받아요. 그 Mac이 꺼져 있어 갱신하지 못하면 만료 2일 전에 직접 갱신해요."

    public var receives: Bool
    public var receivesSwitchName: String
    public var status: String?
    public var isWarning: Bool

    init(standing: LoginSyncStanding?, receives: Bool, spokenName: String) {
        self.receives = receives
        receivesSwitchName = spokenName + " " + Self.receivesTitle
        isWarning = false
        switch standing {
        case nil:
            status = nil
        case .alone:
            status = "다른 Mac에 같은 로그인이 없어요."
        case .shared(let macs, 0):
            status = "다른 Mac \(macs)대와 같은 로그인을 쓰고 있어요."
        case .shared(_, let behind):
            status = "다른 Mac \(behind)대가 새 로그인을 가져가길 기다리고 있어요."
        case .behind(_, let name):
            status = "\(name)에서 갱신한 로그인을 아직 받지 못했어요. 그때까지 이 Mac은 로그인을 갱신하지 않아요."
            isWarning = true
        case .split:
            status = "다른 Mac과 로그인이 갈라졌어요. 한 Mac에서 codex login을 하고 auth.json을 다른 Mac에 다시 복사해 주세요."
            isWarning = true
        }
    }
}
