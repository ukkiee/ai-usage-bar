import Foundation
import Testing
@testable import UsageCore

/// "Codex 로그인 사본" and an Account's "Other Macs" lines (ADR 0011): "Sync"
/// offered on every Mac holding a copy until it is pressed on one; then the
/// block stays on that Mac alone, and on every Mac once that Mac is gone.
@Suite struct LoginSyncBlockTests {
    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    let on = LoginSyncConsentMark(on: true, at: Date(timeIntervalSince1970: 1_796_000_000))
    static let identity = String(repeating: "c", count: 64)

    func account(_ standing: LoginSyncStanding?, expiresAt: Date? = nil, identity: String = Self.identity) -> AccountSnapshot {
        var account = AccountSnapshot(provider: .codex, home: "/h/.codex", name: "codex", isDefault: true)
        account.loginIdentity = identity
        account.loginSync = standing
        account.accessExpiresAt = expiresAt
        return account
    }

    func model(_ standing: LoginSyncStanding?, pressed: Bool = false, state: LoginSyncState? = LoginSyncState(status: .ready), macTotals: Bool = true,
               expiresAt: Date? = nil) -> SettingsModel {
        SettingsModel(snapshot: Snapshot(accounts: [account(standing, expiresAt: expiresAt)], loginSync: state),
                      settings: AppSettings(macTotals: macTotals, codexLoginSync: pressed), launchAtLogin: false,
                      version: "", homeDirectory: "/h", now: .now, timeZone: Self.seoul)
    }

    @Test func syncIsOfferedForACopyUntilItIsOn() {
        let shared = LoginSyncStanding.shared(macs: ["MacBook Air"], behind: 0)
        let peers = [LoginSyncPeer(name: "MacBook Air")]
        let offer = model(shared, state: LoginSyncState(status: .ready, peers: peers)).general.loginSync
        #expect(offer.stage == .offer)
        #expect(offer.button == .sync)
        #expect(offer.lines.map(\.text) == ["MacBook Air에도 같은 로그인이 있어요. 동기화하면 로그인이 끊기지 않아요."])
        let several = model(shared, state: LoginSyncState(status: .ready, peers: peers + [LoginSyncPeer(name: "Mac mini")])).general.loginSync
        #expect(several.lines.first?.text == "다른 Mac 2대에도 같은 로그인이 있어요. 동기화하면 로그인이 끊기지 않아요.")
        // Nothing to offer: alone, or iCloud Sync off.
        #expect(!model(.alone).general.loginSync.isShown)
        #expect(!model(shared, macTotals: false).general.loginSync.isShown)
    }

    @Test func onlyTheMacWhereSyncWasPressedKeepsTheBlockWhileItIsThere() {
        let shared = LoginSyncStanding.shared(macs: ["MacBook Air"], behind: 0)
        let pressedHere = model(shared, pressed: true, state: LoginSyncState(status: .ready, consents: [Self.identity: on])).general.loginSync
        #expect(pressedHere.stage == .on)
        #expect(pressedHere.button == .stopSyncing)
        #expect(pressedHere.lines.map(\.text) == ["동기화하고 있어요."])
        // Pressed on another Mac still there: no block here.
        #expect(!model(shared, state: LoginSyncState(status: .ready, consents: [Self.identity: on], pressedOn: ["MacBook Air"])).general.loginSync.isShown)
        // That Mac gone: every Mac has the block, to stop it.
        #expect(model(shared, state: LoginSyncState(status: .ready, consents: [Self.identity: on])).general.loginSync.stage == .on)
        // Turned off anywhere: offered again.
        #expect(model(shared, pressed: true, state: LoginSyncState(status: .ready, consents: [Self.identity: LoginSyncConsentMark(on: false, at: .now)])).general.loginSync.stage == .offer)
    }

    @Test func theOnBlockNamesMacsToUpdateOrToCopyThisMacsLoginTo() {
        let peers = [LoginSyncPeer(name: "Mac mini", knowsChain: false)]
        let state = LoginSyncState(status: .ready, consents: [Self.identity: on], peers: peers, logins: ["/h/.codex": LoginSyncLogin(peers: peers, cannotReach: ["MacBook Air"])])
        #expect(model(.shared(macs: ["Mac mini"], behind: 1), pressed: true, state: state).general.loginSync.lines.map(\.text) == [
            "동기화하고 있어요.",
            "Mac mini의 앱을 업데이트해 주세요. 그때까지 로그인을 미리 갱신하지 않아요.",
            "MacBook Air에는 codex 계정의 로그인을 넘겨줄 수 없어요. 이 Mac에 있는 codex 계정의 auth.json을 그 Mac에 다시 복사해 주세요.",
        ])
        #expect(SettingsLoginSync.footer == "이 앱이 없는 기기의 사본은 지킬 수 없어요. 그 기기에서는 auth.json을 치워 주세요.")
    }

    /// A Mac this one cannot hand the login to, and a login put back from an old
    /// copy, are mended by copying a newer auth.json, not by signing in again:
    /// the account screen says which file goes where.
    @Test func theAccountLinesAskForAnAuthJSONCopyWhereOneMends() {
        let state = LoginSyncState(status: .ready, consents: [Self.identity: on], logins: ["/h/.codex": LoginSyncLogin(cannotReach: ["MacBook Air"])])
        let ahead = model(.shared(macs: ["MacBook Air"], behind: 1), pressed: true, state: state).accounts.first?.loginSync
        #expect(ahead?.status == "MacBook Air에는 로그인을 넘겨줄 수 없어요. 이 Mac의 auth.json을 그 Mac에 다시 복사해 주세요.")
        #expect(ahead?.isWarning == true)
        #expect(row(.rewound, consent: true)?.status
            == "이 Mac의 로그인이 예전 것으로 돌아갔어요. 새 로그인이 있는 Mac의 auth.json을 이 Mac에 다시 복사해 주세요. 그런 Mac이 없으면 codex login을 다시 해 주세요.")
    }

    /// Two Codex logins: what the files say of one is never said on the
    /// other's screen, and the block names whose auth.json to copy.
    @Test func eachAccountSpeaksOnlyOfTheMacsHoldingItsLogin() {
        var work = account(.shared(macs: ["Mac mini", "MacBook Air"], behind: 1))
        work.home = "/h/.codex-work"
        work.name = "codex-work"
        work.isDefault = false
        let personal = account(.shared(macs: ["MacBook Air"], behind: 0))
        let old = LoginSyncPeer(name: "Mac mini", knowsChain: false)
        let air = LoginSyncPeer(name: "MacBook Air")
        let state = LoginSyncState(status: .ready, consents: [Self.identity: on], peers: [old, air], logins: [
            work.home: LoginSyncLogin(peers: [old, air], cannotReach: ["MacBook Air"]),
            personal.home: LoginSyncLogin(peers: [air]),
        ])
        let model = SettingsModel(snapshot: Snapshot(accounts: [personal, work], loginSync: state), settings: AppSettings(macTotals: true, codexLoginSync: true),
                                  launchAtLogin: false, version: "", homeDirectory: "/h", now: .now, timeZone: Self.seoul)

        #expect(model.account(personal.home)?.loginSync?.status == "다른 Mac 1대와 동기화하고 있어요.")
        #expect(model.account(work.home)?.loginSync?.status == "Mac mini의 앱을 업데이트해 주세요. 그때까지 로그인을 미리 갱신하지 않아요.")
        #expect(model.general.loginSync.lines.map(\.text) == [
            "동기화하고 있어요.",
            "Mac mini의 앱을 업데이트해 주세요. 그때까지 로그인을 미리 갱신하지 않아요.",
            "MacBook Air에는 codex-work 계정의 로그인을 넘겨줄 수 없어요. 이 Mac에 있는 codex-work 계정의 auth.json을 그 Mac에 다시 복사해 주세요.",
        ])
    }

    func row(_ standing: LoginSyncStanding, consent: Bool, expiresAt: Date? = nil) -> SettingsAccountLoginSync? {
        model(standing, state: LoginSyncState(status: .ready, consents: consent ? [Self.identity: on] : [:]), expiresAt: expiresAt).accounts.first?.loginSync
    }

    @Test func theAccountLinesSayHowTheLoginStands() {
        #expect(row(.shared(macs: ["MacBook Air"], behind: 0), consent: false)?.status == "MacBook Air에도 이 로그인이 있어요. 설정에서 동기화해 주세요.")
        #expect(row(.shared(macs: ["MacBook Air", "Mac mini"], behind: 1), consent: false)?.status == "다른 Mac 2대에도 이 로그인이 있어요. 설정에서 동기화해 주세요.")
        // 2026-12-20 05:10 UTC, 14:10 in Seoul: Codex renews five minutes before.
        let expiry = Date(timeIntervalSince1970: 1_797_743_400)
        #expect(row(.behind(macID: "m", macName: "MacBook Air"), consent: false, expiresAt: expiry)?.status
            == "MacBook Air에서 갱신한 로그인을 받으려면 설정에서 동기화해 주세요. 12월 20일 14:05까지 받지 못하면 로그인이 끊길 수 있어요.")
        // A Mac that receives: Sync is on from another Mac, nothing pressed here.
        #expect(row(.shared(macs: ["MacBook Air"], behind: 0), consent: true)?.status == "다른 Mac 1대와 동기화하고 있어요.")
        #expect(row(.shared(macs: ["MacBook Air"], behind: 1), consent: true)?.status == "다른 Mac 1대가 새 로그인을 가져가길 기다리고 있어요.")
        #expect(row(.behind(macID: "m", macName: "MacBook Air"), consent: true)?.status
            == "MacBook Air에서 갱신한 로그인을 아직 받지 못했어요. 그때까지 이 Mac은 로그인을 갱신하지 않아요.")
        #expect(row(.rewound, consent: true)?.isWarning == true)
        // Off and alone: no section at all; on and alone: a line.
        #expect(row(.alone, consent: false) == nil)
        #expect(row(.alone, consent: true)?.status == "다른 Mac에 같은 로그인이 없어요.")
    }

    @Test func theICloudSyncCardNamesTheFingerprints() {
        #expect(SettingsMacTotals.confirmDetails == [
            "올리는 것: 토큰 수, Mac 이름·앱 버전·노트북 여부, Codex 로그인 지문(되돌릴 수 없는 해시)",
            "올리지 않는 것: 로그인 정보(동기화하는 Mac끼리 주고받는 암호화된 로그인 제외), 이메일, 프롬프트, 경로",
        ])
    }
}
