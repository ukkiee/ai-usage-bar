import Foundation
import Testing
@testable import UsageCore

/// "Codex 로그인 사본" in settings (ADR 0010): no switch; the block shows only
/// where a key matters, and putting a key in is the consent.
@Suite(.serialized) struct LoginSyncKeyBlockTests {
    let key = LoginSyncKey.generate()
    let source = SyncMac(uuid: "AAAAAAAA-0000-0000-0000-000000000001", name: "책상 Mac")
    let receiver = SyncMac(uuid: "BBBBBBBB-0000-0000-0000-000000000002", name: "노트북")
    static let footerKo = "이 앱이 없는 기기(Linux 서버 등)에 복사한 로그인은 지키지 못해요. 그 기기에서는 auth.json을 다른 이름으로 옮긴 뒤 codex login으로 따로 로그인해 주세요."
    static let footerEn = "A login copied to a device without this app (a Linux server, say) can't be protected. There, rename auth.json, then sign in separately with codex login."

    func block(_ standing: LoginSyncStanding?, key: LoginSyncState.Key, macTotals: Bool = true, isCopy: Bool = false,
               state: LoginSyncState? = nil, accounts: Bool = true) -> SettingsLoginSync {
        var account = AccountSnapshot(provider: .codex, home: "/h/.codex", name: "codex", isDefault: true)
        account.loginSync = standing
        account.isCopy = isCopy
        let snapshot = Snapshot(accounts: accounts ? [account] : [], loginSync: state ?? LoginSyncState(status: .ready, key: key))
        return SettingsModel(snapshot: snapshot, settings: AppSettings(macTotals: macTotals, codexLoginSync: key == .ready), launchAtLogin: false,
                             version: "", homeDirectory: "/h", now: .now).general.loginSync
    }

    func block(_ mac: SyncMac, _ snapshot: Snapshot) -> SettingsLoginSync {
        SettingsModel(snapshot: snapshot, settings: SettingsStore(environment: mac.machine.environment).load(), launchAtLogin: false,
                      version: "", homeDirectory: mac.machine.home, now: mac.machine.clock.now()).general.loginSync
    }

    // MARK: When it shows

    @Test func itShowsForACopyAKeyInUseOrAKeyLeft() {
        #expect(block(.shared(macs: ["Air"], behind: 0), key: .off).stage == .noKey)
        #expect(block(.behind(macID: "m", macName: "Air"), key: .off).stage == .noKey)
        #expect(block(.alone, key: .ready).stage == .inUse)
        #expect(block(nil, key: .ready, accounts: false).stage == .inUse)
        #expect(block(.alone, key: .unused).stage == .keyLeft)
    }

    @Test func itStaysAwayWithoutACopyOrAKey() {
        // The same account signed in on its own on each Mac stands alone.
        #expect(!block(.alone, key: .off).isShown)
        #expect(!block(nil, key: .off, accounts: false).isShown)
        // A local copy is never renewed nor shared.
        #expect(!block(.shared(macs: ["Air"], behind: 0), key: .off, isCopy: true).isShown)
        // "iCloud Sync" off: nothing of Login Sync is known.
        #expect(!block(.shared(macs: ["Air"], behind: 0), key: .ready, macTotals: false).isShown)
    }

    // MARK: The four states

    @Test func theFourStatesSayWhatToDoAndOfferTheirButtons() {
        let noKey = block(.shared(macs: ["MacBook Air"], behind: 0), key: .off,
                          state: LoginSyncState(status: .ready, key: .off, peers: [LoginSyncPeer(name: "MacBook Air", hasKey: false)]))
        #expect(noKey.buttons == [.makeKey, .pasteKey])
        #expect(noKey.quietButton == nil)
        #expect(noKey.lines.map(\.text) == ["MacBook Air에도 같은 Codex 로그인이 있어요. 두 Mac에 같은 키를 넣으면 갱신한 로그인을 암호화해 iCloud로 주고받아요. 키가 없으면 한 Mac이 갱신할 때 다른 Mac의 로그인이 끊길 수 있어요."])

        let elsewhere = block(.shared(macs: ["MacBook Air"], behind: 0), key: .missing,
                              state: LoginSyncState(status: .ready, key: .missing, peers: [LoginSyncPeer(name: "MacBook Air", hasKey: true)]))
        #expect(elsewhere.stage == .keyOnOtherMac)
        #expect(elsewhere.buttons == [.pasteKey])
        #expect(elsewhere.quietButton == .makeKey)
        #expect(elsewhere.lines.map(\.text) == ["MacBook Air에서 \"키 복사\"를 누르고, 여기서 \"붙여넣은 키 쓰기\"를 눌러 주세요. 같은 키를 넣어야 그 Mac이 갱신한 로그인을 받을 수 있어요."])

        let inUse = block(.shared(macs: ["MacBook Air", "Mac mini"], behind: 0), key: .ready,
                          state: LoginSyncState(status: .ready, key: .ready, sameKey: 1,
                                                peers: [LoginSyncPeer(name: "Mac mini", hasKey: false), LoginSyncPeer(name: "MacBook Air", hasKey: true)]))
        #expect(inUse.stage == .inUse)
        #expect(inUse.buttons == [.copyKey, .removeKey])
        #expect(inUse.lines == [
            .init(text: "같은 키를 쓰는 다른 Mac 1대와 연결돼 있어요.", isWarning: false),
            .init(text: "Mac mini에는 아직 키가 없어요. 그 Mac에서 \"붙여넣은 키 쓰기\"를 누를 때까지 미리 갱신하지 않아요.", isWarning: true),
        ])

        let left = block(.alone, key: .unused)
        #expect(left.buttons == [.useKeptKey, .removeKey])
        #expect(left.lines.map(\.text) == ["이 Mac에 예전에 쓰던 키가 있어요. 쓰면 로그인을 암호화해 iCloud로 주고받아요."])

        #expect(SettingsLoginSync.footer == Self.footerKo)
        #expect([SettingsLoginSync.KeyButton.makeKey, .pasteKey, .copyKey, .useKeptKey, .removeKey].map(\.title)
            == ["새 키 만들기", "붙여넣은 키 쓰기", "키 복사", "이 키 쓰기", "키 지우기"])
    }

    @Test func severalMacsAreCountedOrListed() {
        #expect(SettingsLoginSync.sameLogin(["MacBook Air", "Mac mini"]).hasPrefix("다른 Mac 2대에도 같은 Codex 로그인이 있어요. 모든 Mac에"))
        #expect(SettingsLoginSync.copyFrom(["MacBook Air", "Mac mini"]).hasPrefix("MacBook Air, Mac mini 가운데 한 Mac에서 \"키 복사\""))
    }

    @Test func theFourStatesInEnglish() {
        let (texts, buttons) = AppLanguage.$override.withValue(.english) {
            (
                [
                    SettingsLoginSync.sameLogin(["MacBook Air"]),
                    SettingsLoginSync.copyFrom(["MacBook Air"]),
                    SettingsLoginSync.noKeyYet(["MacBook Air"]),
                    block(.alone, key: .unused).lines.first?.text ?? "",
                    SettingsLoginSync.footer,
                ],
                [SettingsLoginSync.KeyButton.makeKey, .pasteKey, .copyKey, .useKeptKey, .removeKey].map(\.title)
            )
        }
        #expect(texts == [
            "MacBook Air has the same Codex login. Put the same key on both Macs to pass renewed logins through iCloud, encrypted. Without it, one Mac renewing can end the login on the other.",
            "On MacBook Air, click \"Copy Key\", then click \"Use Pasted Key\" here. This Mac needs the same key to take the login that Mac renews.",
            "MacBook Air has no key yet. Nothing is renewed early until \"Use Pasted Key\" is clicked there.",
            "This Mac has a key from before. Using it passes logins through iCloud, encrypted.",
            Self.footerEn,
        ])
        #expect(buttons == ["Make New Key", "Use Pasted Key", "Copy Key", "Use This Key", "Remove Key"])
    }

    // MARK: The key file and the consent

    /// The engine tells a key left from before without reading it, and uses none.
    @Test(arguments: [false, true])
    func aKeyFileLeftIsSeenNotUsed(left: Bool) async throws {
        source.login(refresh: "r1", daysLeft: 8)
        try source.detectOnly(keyLeft: left ? key : nil)
        let keyPath = LoginSyncKeyStore(environment: source.machine.environment).path
        let reads = KeyReads()
        source.machine.files.beforeRead { if $0 == keyPath { reads.add() } }

        let snapshot = await source.round()

        #expect(snapshot.loginSync?.key == (left ? .unused : .off))
        #expect(source.rawFile?.keys.contains("keyCheck") == false)
        #expect(reads.count == 0)
    }

    /// A Mac with no Codex login runs no pass, yet a key file left there shows
    /// with its buttons, and "Remove Key" takes it away. Neither touches the
    /// Login Sync folder nor reads the key.
    @Test(arguments: [false, true])
    func aKeyLeftOnAMacWithoutACodexLoginCanBeRemoved(left: Bool) async throws {
        try source.detectOnly(keyLeft: left ? key : nil)
        let keyPath = LoginSyncKeyStore(environment: source.machine.environment).path
        let reads = KeyReads()
        source.machine.files.beforeRead { if $0 == keyPath { reads.add() } }

        let snapshot = await source.round()

        #expect(!snapshot.accounts.contains { $0.provider == .codex })
        let shown = block(source, snapshot)
        #expect(shown.stage == (left ? .keyLeft : nil))
        #expect(shown.buttons == (left ? [.useKeptKey, .removeKey] : []))

        if left {
            _ = try LoginSyncConsent(environment: source.machine.environment, settings: SettingsStore(environment: source.machine.environment)).remove()
            _ = await source.engine.settingsChanged()
            let after = await source.engine.waitForLoginSync()

            #expect(!LoginSyncKeyStore(environment: source.machine.environment).mayExist)
            #expect(!block(source, after).isShown)
        }
        #expect(!source.machine.cloud.calls.contains { $0.contains(LoginSyncKeeper.folderName) })
        #expect(reads.count == 0)
    }

    @Test func removeKeyTakesTheKeyAndTheConsentOutOfTheNextPass() async throws {
        try source.holdLoginAhead(of: receiver, key: key)
        try source.turnOn(key: key)
        await source.round()
        await source.round()
        #expect(source.record?.logins.first?.sealed != nil)

        let settings = try LoginSyncConsent(environment: source.machine.environment, settings: SettingsStore(environment: source.machine.environment)).remove()
        _ = await source.engine.settingsChanged()
        let snapshot = await source.engine.waitForLoginSync()

        #expect(!settings.codexLoginSync)
        #expect(!SettingsStore(environment: source.machine.environment).load().codexLoginSync)
        #expect(LoginSyncKeyStore(environment: source.machine.environment).load() == .missing)
        let file = try #require(source.rawFile)
        #expect(file["keyCheck"] == nil)
        let logins = try #require(file["logins"] as? [[String: Any]])
        #expect(logins.map { $0.keys.sorted() } == [SyncMac.fingerprintFields])
        #expect(snapshot.loginSync?.key == .off)
    }

    @Test func aKeyFileThatIsNotRemovedLeavesTheConsent() throws {
        try source.turnOn(key: key)
        source.machine.files.refuseRemovals()

        #expect(throws: LoginSyncConsent.Failure.self) {
            try LoginSyncConsent(environment: source.machine.environment, settings: SettingsStore(environment: source.machine.environment)).remove()
        }

        #expect(SettingsStore(environment: source.machine.environment).load().codexLoginSync)
        #expect(LoginSyncKeyStore(environment: source.machine.environment).load() == .key(key))
    }

    @Test func useThisKeyPutsTheKeyCheckInTheFile() async throws {
        try source.holdLoginAhead(of: receiver, key: key)
        try source.detectOnly(keyLeft: key)
        await source.round()
        #expect(source.rawFile?.keys.contains("keyCheck") == false)

        let settings = try LoginSyncConsent(environment: source.machine.environment, settings: SettingsStore(environment: source.machine.environment)).useKept()
        _ = await source.engine.settingsChanged()
        let snapshot = await source.engine.waitForLoginSync()

        #expect(settings.codexLoginSync)
        #expect(snapshot.loginSync?.key == .ready)
        #expect(source.rawFile?["keyCheck"] as? String == key.check)
        #expect(block(source, snapshot).stage == .inUse)
    }

    @Test func useThisKeyWithTheFileGoneChangesNothing() throws {
        try source.detectOnly()

        #expect(throws: LoginSyncConsent.Failure.noKeyFile) {
            try LoginSyncConsent(environment: source.machine.environment, settings: SettingsStore(environment: source.machine.environment)).useKept()
        }
        #expect(!SettingsStore(environment: source.machine.environment).load().codexLoginSync)
    }

    @Test func aPastedKeyIsTheConsent() async throws {
        try source.holdLoginAhead(of: receiver, key: key)
        try source.detectOnly()

        _ = try LoginSyncConsent(environment: source.machine.environment, settings: SettingsStore(environment: source.machine.environment)).use(key)
        await source.round()
        await source.round()

        #expect(SettingsStore(environment: source.machine.environment).load().codexLoginSync)
        #expect(source.record?.keyCheck == key.check)
        #expect(source.record?.logins.first?.sealed != nil)
    }

    /// A settings file an app with the switch wrote, the switch on and a key
    /// saved: the key goes on being used, with no button pressed.
    @Test func aMacThatHadItOnKeepsUsingItsKey() async throws {
        try source.holdLoginAhead(of: receiver, key: key)
        try LoginSyncKeyStore(environment: source.machine.environment).save(key)
        source.machine.writeJSON(["macTotals": true, "codexLoginSync": true], to: SettingsStore(environment: source.machine.environment).path)

        await source.round()
        let snapshot = await source.round()

        #expect(snapshot.loginSync?.key == .ready)
        #expect(source.record?.keyCheck == key.check)
        #expect(source.record?.logins.first?.sealed != nil)
    }
}

private final class KeyReads: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = 0
    var count: Int { lock.withLock { seen } }
    func add() { lock.withLock { seen += 1 } }
}
