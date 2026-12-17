import Foundation
import Testing
@testable import UsageCore

/// One Mac in a Mac Totals test: a fake machine of its own with its logins and
/// logs. Macs share iCloud Drive through `sendLedger(to:)`, which copies this
/// Mac's Mac Ledger into another's drive, as iCloud would.
///
/// Prices are the measured entries: claude-opus-5-5 input 4e-6, output 2e-5.
final class TestMac: @unchecked Sendable {
    /// 2026-12-01 12:00 in Seoul, a Tuesday.
    static let now = iso("2026-12-01T03:00:00Z")
    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    let machine: FakeMachine
    let engine: UsageEngine

    init(uuid: String?, name: String, kind: MacKind? = .laptop, version: String? = "0.3.0") {
        machine = FakeMachine(now: Self.now)
        machine.mac = FakeMac(uuid: uuid, name: name, macKind: kind, version: version)
        engine = UsageEngine(environment: machine.environment, priceTable: PriceTableSource(bundled: Fixture.data("prices-measured.json")))
    }

    var macID: String { MacTotalsMac.this(machine.environment)!.id }
    var ledgerName: String { macID + ".json" }
    var cloud: FakeCloudDrive { machine.cloud }

    func turnOn(_ on: Bool = true) throws {
        _ = try SettingsStore(environment: machine.environment).update { $0.macTotals = on }
    }

    func hide(_ folder: String) throws {
        _ = try SettingsStore(environment: machine.environment).update { $0.setShown(false, for: self.machine.path(folder)) }
    }

    /// A Claude login in `folder` (".claude" is the Default Account) whose
    /// `.claude.json` names its user and organization; nil leaves one out.
    func claudeLogin(_ folder: String = ".claude", user: String?, organization: String?, email: String = "me@example.com") {
        machine.makeClaudeAccount(folder)
        var oauth: [String: Any] = ["emailAddress": email]
        oauth["accountUuid"] = user
        oauth["organizationUuid"] = organization
        let file = folder == ".claude" ? machine.home + "/.claude.json" : machine.path(folder) + "/.claude.json"
        machine.writeJSON(["oauthAccount": oauth], to: file)
    }

    /// One Claude message, in a log file of its own.
    func claudeTokens(_ folder: String = ".claude", at time: String, input: Int = 0, output: Int = 0) {
        let id = UUID().uuidString
        machine.writeLog([LedgerLog.claude(id: id, request: "r-" + id, session: "s", at: time, input: input, output: output)], to: folder + "/projects/-w/\(id).jsonl")
    }

    func refresh() async -> Snapshot {
        await engine.refresh()
        _ = await engine.waitForTokenLedger()
        return await engine.waitForMacTotals()
    }

    func panel(_ snapshot: Snapshot, chartUnit: ChartUnit = .cost) -> PanelModel {
        PanelModel(snapshot: snapshot, now: machine.clock.now(), timeZone: Self.seoul, chartUnit: chartUnit)
    }

    func sendLedger(to other: TestMac) throws {
        let data = try #require(cloud.file(ledgerName))
        other.cloud.put(data, name: ledgerName)
    }

    var writes: Int { cloud.calls.filter { $0.hasPrefix("write ") }.count }
}

extension PanelModel {
    func row(_ name: String, from mac: String? = nil) -> PanelTokenRow? {
        tokenTable?.rows.first { $0.name == name && $0.otherMac == mac }
    }
}

/// "Today" of a row: tokens over cost.
func today(_ row: PanelTokenRow?) -> String? {
    row.map { $0.cells[0].tokens + " " + $0.cells[0].cost }
}

/// Mac Totals (ADR 0005): each Mac writes its own Mac Ledger to iCloud Drive
/// and adds up the others'.
@Suite struct MacTotalsTests {
    let air = TestMac(uuid: "AIR-UUID", name: "MacBook Air")
    let mini = TestMac(uuid: "MINI-UUID", name: "Mac mini")

    // MARK: Off by default

    @Test func offUntilTurnedOnNothingTouchesICloudDrive() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000)
        air.cloud.put(Data("{}".utf8), name: "0123456789abcdef.json")
        let calls = air.cloud.calls.count

        let snapshot = await air.refresh()

        #expect(air.cloud.calls.count == calls)
        #expect(snapshot.macTotals == nil)
        #expect(air.panel(snapshot).macTotalsLine == nil)
        #expect(SettingsMacTotals(isOn: false, state: nil, now: TestMac.now).note == nil)
    }

    @Test func turningOffDeletesThisMacsLedgerAndStopsTouchingICloudDrive() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        try air.turnOn()
        _ = await air.refresh()
        #expect(air.cloud.file(air.ledgerName) != nil)

        try air.turnOn(false)
        _ = await air.engine.settingsChanged()
        let snapshot = await air.engine.waitForMacTotals()
        let calls = air.cloud.calls.count
        _ = await air.refresh()

        #expect(air.cloud.file(air.ledgerName) == nil)
        #expect(snapshot.macTotals == nil)
        #expect(air.cloud.calls.count == calls)
    }

    // MARK: Adding up

    @Test func aLoginOnTwoMacsAddsUpInOneRowPricedHere() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000, output: 20_000)
        mini.claudeLogin(user: "user-1", organization: "org-1")
        mini.claudeTokens(at: "2026-12-01T02:00:00Z", output: 5_000)
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        try air.sendLedger(to: mini)
        mini.machine.clock.advance(by: 4 * 60)

        let panel = mini.panel(await mini.refresh())

        // 30,000 here ($0.44) and 5,000 there ($0.10).
        #expect(panel.tokenTable?.rows.count == 1)
        #expect(today(panel.row("claude")) == "35.0K $0.54")
        #expect(panel.tokenTable?.total == nil)
        #expect(panel.usageChart?.bars.last?.hoverText == "12. 1. (화) · $0.54")
        #expect(panel.macTotalsLine?.text == "iCloud 동기화 · MacBook Air 4분 전")
        #expect(panel.macTotalsLine?.isWarning == false)
    }

    @Test func oneLoginInAnotherOrganizationStaysApartUnderItsMacsName() async throws {
        air.claudeLogin(user: "user-1", organization: "org-team")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000, output: 20_000)
        mini.claudeLogin(user: "user-1", organization: "org-personal")
        mini.claudeTokens(at: "2026-12-01T02:00:00Z", output: 5_000)
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        try air.sendLedger(to: mini)

        let panel = mini.panel(await mini.refresh())

        #expect(today(panel.row("claude")) == "5.0K $0.10")
        #expect(today(panel.row("claude", from: "MacBook Air")) == "30.0K $0.44")
        #expect(today(panel.tokenTable?.total) == "35.0K $0.54")
    }

    @Test func aLoginWhoseIdentityCannotBeReadIsNeverMerged() async throws {
        air.claudeLogin(user: "user-1", organization: nil)
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000, output: 20_000)
        mini.claudeLogin(user: "user-1", organization: "org-1")
        mini.claudeTokens(at: "2026-12-01T02:00:00Z", output: 5_000)
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        try air.sendLedger(to: mini)

        let panel = mini.panel(await mini.refresh())

        #expect(today(panel.row("claude")) == "5.0K $0.10")
        #expect(today(panel.row("claude", from: "MacBook Air")) == "30.0K $0.44")
    }

    @Test func codexLoginsMatchByTheUserAndWorkspaceInTheirIDToken() async throws {
        for (mac, tokens) in [(air, 1_000), (mini, 3_000)] {
            mac.machine.makeCodexAccount(".codex", accountID: "acct-main")
            var auth = Codex.auth(token: "t", refreshToken: "r", accountID: "acct-main")
            var fields = auth["tokens"] as! [String: Any]
            fields["id_token"] = MacTotalsTests.idToken(user: "user-9", workspace: "ws-1")
            auth["tokens"] = fields
            mac.machine.writeJSON(auth, to: mac.machine.path(".codex") + "/auth.json")
            mac.machine.writeLog([
                LedgerLog.sessionMeta(creator: "acct-main", at: "2026-12-01T01:00:00Z"),
                LedgerLog.turnContext(model: "gpt-6.2-astra", at: "2026-12-01T01:00:01Z"),
                LedgerLog.tokenCount(at: "2026-12-01T01:00:02Z", total: .init(input: tokens, total: tokens), last: .init(input: tokens, total: tokens)),
            ], to: ".codex/sessions/2026/12/01/rollout-a.jsonl")
            try mac.turnOn()
        }
        _ = await air.refresh()
        try air.sendLedger(to: mini)

        let panel = mini.panel(await mini.refresh())

        #expect(panel.tokenTable?.rows.count == 1)
        #expect(panel.tokenTable?.rows.first?.cells[0].tokens == "4.0K")
    }

    // MARK: Hidden Accounts

    @Test func aLoginHiddenHereHidesItsOtherMacTokensToo() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000)
        mini.claudeLogin(user: "user-1", organization: "org-1")
        mini.claudeLogin(".claude-sub", user: "user-2", organization: "org-2")
        mini.claudeTokens(".claude-sub", at: "2026-12-01T02:00:00Z", output: 5_000)
        try mini.hide(".claude")
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        try air.sendLedger(to: mini)

        let panel = mini.panel(await mini.refresh())

        #expect(panel.tokenTable?.rows.map(\.name) == ["claude-sub"])
        #expect(panel.usageChart?.bars.last?.hoverText == "12. 1. (화) · $0.10")
    }

    @Test func aLoginFoundOnlyOnOtherMacsIsHiddenOnlyWhereEveryOneOfThemHidesIt() async throws {
        let studio = TestMac(uuid: "STUDIO-UUID", name: "Mac Studio")
        for mac in [air, studio] {
            mac.claudeLogin(".claude-work", user: "user-3", organization: "org-3")
            mac.claudeTokens(".claude-work", at: "2026-12-01T01:00:00Z", output: 1_000)
            try mac.turnOn()
        }
        air.claudeLogin(".claude-side", user: "user-4", organization: "org-4")
        air.claudeTokens(".claude-side", at: "2026-12-01T01:00:00Z", output: 1_000)
        try air.hide(".claude-work")
        try air.hide(".claude-side")
        mini.claudeLogin(user: "user-1", organization: "org-1")
        try mini.turnOn()
        _ = await air.refresh()
        _ = await studio.refresh()
        try air.sendLedger(to: mini)
        try studio.sendLedger(to: mini)

        let panel = mini.panel(await mini.refresh())

        // claude-work is shown on Mac Studio; claude-side is hidden on its only Mac.
        #expect(panel.tokenTable?.rows.map(\.name) == ["claude", "claude-work"])
        #expect(panel.row("claude-work", from: "Mac Studio 외 1대")?.cells[0].tokens == "2.0K")
    }

    // MARK: What a Mac Ledger holds and when it is written

    @Test func theLedgerHoldsNoCredentialEmailIDOrPath() async throws {
        air.claudeLogin(user: "user-raw-id", organization: "org-raw-id", email: "secret@example.com")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000)
        try air.turnOn()
        _ = await air.refresh()

        let text = String(decoding: try #require(air.cloud.file(air.ledgerName)), as: UTF8.self)

        for secret in ["secret@example.com", "user-raw-id", "org-raw-id", ".claude-token", air.machine.home, "projects", "AIR-UUID"] {
            #expect(!text.contains(secret), "found \(secret)")
        }
        #expect(text.contains("claude-opus-5-5"))
        #expect(text.contains("\"name\":\"MacBook Air\""))
    }

    @Test func theLedgerIsWrittenWhenItChangesOrAnHourAfterTheLastWrite() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000)
        try air.turnOn()
        _ = await air.refresh()
        #expect(air.writes == 1)

        _ = await air.refresh()
        #expect(air.writes == 1)

        air.claudeTokens(at: "2026-12-01T02:00:00Z", output: 100)
        _ = await air.refresh()
        #expect(air.writes == 2)

        air.machine.clock.advance(by: 59 * 60)
        _ = await air.refresh()
        #expect(air.writes == 2)

        air.machine.clock.advance(by: 60)
        _ = await air.refresh()
        #expect(air.writes == 3)
    }

    @Test(.holdsAThread) func aPassWaitingOnICloudDriveHoldsUpNoRefresh() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        try air.turnOn()
        let gate = Gate()
        air.cloud.onCall { _ in gate.hold() }

        let snapshot = await air.engine.refresh()

        #expect(snapshot.macTotals?.status == .checking)
        try await air.machine.waitUntil("the pass reached iCloud Drive") { gate.reached }
        gate.open()
        #expect(await air.engine.waitForMacTotals().macTotals?.status == .ready)
    }

    // MARK: When iCloud Drive cannot be used

    @Test func withICloudDriveOffNothingIsMadeOrWritten() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.cloud.turnOffDrive()
        try air.turnOn()

        let snapshot = await air.refresh()

        #expect(snapshot.macTotals?.status == .iCloudDriveOff)
        #expect(air.cloud.calls.allSatisfy { $0.hasPrefix("item ") })
        let note = SettingsModel(snapshot: snapshot, settings: AppSettings(macTotals: true), launchAtLogin: false, version: "", homeDirectory: "", now: .now).general.macTotals
        #expect(note.note == "이 Mac에서 iCloud Drive가 꺼져 있어요. 시스템 설정 > Apple 계정 > iCloud에서 켜세요.")
        #expect(note.isWarning)
    }

    @Test func aDeniedAccessIsShownWithWhereToAllowIt() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.cloud.refuseAccess()
        try air.turnOn()

        let snapshot = await air.refresh()

        #expect(snapshot.macTotals?.status == .accessDenied)
        #expect(air.panel(snapshot).macTotalsLine?.text == "iCloud 동기화 · iCloud Drive 접근 거부됨")
        #expect(air.panel(snapshot).macTotalsLine?.isWarning == true)
        #expect(SettingsMacTotals(isOn: true, state: snapshot.macTotals, now: TestMac.now).note == "iCloud Drive 접근이 거부됐어요. 시스템 설정 > 개인정보 보호 및 보안 > 파일 및 폴더에서 허용할 수 있는지 확인하세요.")
    }

    @Test func aMacWithoutAHardwareUUIDWritesNothing() async throws {
        let unknown = TestMac(uuid: nil, name: "Mac")
        unknown.claudeLogin(user: "user-1", organization: "org-1")
        try unknown.turnOn()

        let snapshot = await unknown.refresh()

        #expect(snapshot.macTotals?.status == .noMacID)
        #expect(unknown.cloud.calls.isEmpty)
    }

    @Test func aFailedWriteIsShownAndTheOtherMacsStillAdd() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000, output: 20_000)
        mini.claudeLogin(user: "user-1", organization: "org-1")
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        try air.sendLedger(to: mini)
        mini.cloud.failWrites()

        let snapshot = await mini.refresh()
        let panel = mini.panel(snapshot)

        #expect(today(panel.row("claude")) == "30.0K $0.44")
        #expect(panel.macTotalsLine?.text == "iCloud 동기화 · MacBook Air 방금 · 이 Mac 값을 올리지 못함")
        #expect(panel.macTotalsLine?.isWarning == true)
        #expect(SettingsMacTotals(isOn: true, state: snapshot.macTotals, now: TestMac.now).note == "이 Mac 값을 올리지 못했어요.")
    }

    // MARK: Files iCloud has not downloaded

    @Test func aFileKeptInTheCloudIsNotReadButAskedForAndAddedOnceDownloaded() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000, output: 20_000)
        mini.claudeLogin(user: "user-1", organization: "org-1")
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        mini.cloud.put(try #require(air.cloud.file(air.ledgerName)), name: air.ledgerName, isDataless: true)
        let path = mini.cloud.folder + "/" + air.ledgerName

        let before = mini.panel(await mini.refresh())

        #expect(!mini.cloud.calls.contains("read " + path))
        // Asked again by every pass until iCloud brings it.
        #expect(!mini.cloud.downloadRequests.isEmpty && mini.cloud.downloadRequests.allSatisfy { $0 == path })
        #expect(today(before.row("claude")) == "0 $0.00")
        #expect(before.macTotalsLine?.text == "iCloud 동기화 · 다른 Mac 동기화 중")
        #expect(before.macTotalsLine?.isWarning == false)

        mini.cloud.download(air.ledgerName)
        let after = mini.panel(await mini.refresh())

        #expect(today(after.row("claude")) == "30.0K $0.44")
        #expect(after.macTotalsLine?.text == "iCloud 동기화 · MacBook Air 방금")
    }

    @Test func aFileThatGoesBackToTheCloudKeepsItsLastValues() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000, output: 20_000)
        mini.claudeLogin(user: "user-1", organization: "org-1")
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        try air.sendLedger(to: mini)
        _ = await mini.refresh()
        mini.cloud.put(try #require(air.cloud.file(air.ledgerName)), name: air.ledgerName, isDataless: true)

        let panel = mini.panel(await mini.refresh())

        #expect(today(panel.row("claude")) == "30.0K $0.44")
        #expect(panel.macTotalsLine?.text == "iCloud 동기화 · MacBook Air 동기화 중")
        #expect(panel.macTotalsLine?.isWarning == false)
    }

    @Test func aFileOnItsWayIsReadTenSecondsAfterICloudBringsItWithoutARound() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000, output: 20_000)
        mini.claudeLogin(user: "user-1", organization: "org-1")
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        mini.cloud.put(try #require(air.cloud.file(air.ledgerName)), name: air.ledgerName, isDataless: true)
        let path = mini.cloud.folder + "/" + air.ledgerName
        _ = await mini.refresh()
        mini.cloud.download(air.ledgerName)
        try await mini.machine.waitUntil("the next pass waits on the clock") { mini.machine.clock.sleeperCount == 1 }

        mini.machine.clock.advance(by: 10)
        try await mini.machine.waitUntil("the file is read with no refresh") { mini.cloud.calls.contains("read " + path) }
        let panel = mini.panel(await mini.engine.waitForMacTotals())

        #expect(today(panel.row("claude")) == "30.0K $0.44")
        #expect(panel.macTotalsLine?.text == "iCloud 동기화 · MacBook Air 방금")
    }

    @Test func aFileStillInTheCloudFifteenMinutesAfterItWasFirstAskedForIsAWarning() async throws {
        mini.claudeLogin(user: "user-1", organization: "org-1")
        try mini.turnOn()
        mini.cloud.put(Data("{}".utf8), name: "00000000000000aa.json", isDataless: true)
        _ = await mini.refresh()

        mini.machine.clock.advance(by: 14 * 60 + 59)
        let waiting = mini.panel(await mini.refresh())
        mini.machine.clock.advance(by: 1)
        let delayed = await mini.refresh()

        #expect(waiting.macTotalsLine?.text == "iCloud 동기화 · 다른 Mac 동기화 중")
        #expect(waiting.macTotalsLine?.isWarning == false)
        #expect(mini.panel(delayed).macTotalsLine?.text == "iCloud 동기화 · 다른 Mac 동기화 지연")
        #expect(mini.panel(delayed).macTotalsLine?.isWarning == true)
        let device = try #require(SettingsMacTotals(isOn: true, state: delayed.macTotals, now: mini.machine.clock.now()).devices.last)
        #expect(device.detail == "동기화 지연")
        #expect(device.isWarning)
        #expect(!device.isSyncing && !device.isNamePending)
    }

    // MARK: The list in settings

    @Test func settingsListThisMacFirstThenEachOtherMacWithItsVersionAndAge() async throws {
        let studio = TestMac(uuid: "STUDIO-UUID", name: "Mac Studio", kind: .desktop, version: nil)
        air.claudeLogin(user: "user-1", organization: "org-1")
        studio.claudeLogin(user: "user-1", organization: "org-1")
        studio.claudeTokens(at: "2026-12-01T01:00:00Z", input: 1_000)
        try air.turnOn()
        try studio.turnOn()
        _ = await studio.refresh()
        try studio.sendLedger(to: air)
        air.cloud.put(Data("{}".utf8), name: "00000000000000aa.json", isDataless: true)
        air.machine.clock.advance(by: 4 * 60)

        let snapshot = await air.refresh()
        let list = SettingsModel(snapshot: snapshot, settings: AppSettings(macTotals: true), launchAtLogin: false, version: "", homeDirectory: "", now: air.machine.clock.now()).general.macTotals

        #expect(list.devices.map(\.name) == ["MacBook Air", "Mac Studio", "다른 Mac"])
        #expect(list.devices.map(\.isThisMac) == [true, false, false])
        #expect(list.devices.map(\.kind) == [.laptop, .desktop, nil])
        #expect(list.devices.map(\.detail) == ["AI Usage Bar 0.3.0 · 지금 사용 중", "4분 전 업데이트", "동기화 중"])
        #expect(list.devices.map(\.isWarning) == [false, false, false])
        #expect(list.devices.map(\.isSyncing) == [false, false, true])
        #expect(list.devices.map(\.isNamePending) == [false, false, true])
        #expect(list.devices[0].accessibilityLabel == "MacBook Air, 이 Mac, AI Usage Bar 0.3.0, 지금 사용 중")
        #expect(list.note == nil)
    }

    @Test func theLedgerSaysWhichAppAndWhatKindOfMacWroteIt() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        try air.turnOn()
        _ = await air.refresh()

        guard case .ledger(let ledger) = MacLedgerCoding.decode(try #require(air.cloud.file(air.ledgerName))) else {
            Issue.record("this Mac's ledger does not read")
            return
        }
        #expect(ledger.kind == .laptop)
        #expect(ledger.appVersion == "0.3.0")
    }

    // MARK: Files that are left out

    @Test func aMacLedgerOlderThanThirtyOneDaysIsLeftOut() async throws {
        mini.claudeLogin(user: "user-1", organization: "org-1")
        try mini.turnOn()
        let old = TestMac.now.addingTimeInterval(-32 * 24 * 60 * 60)
        mini.cloud.put(MacLedger(macID: "00000000000000aa", macName: "Old Mac", writtenAt: old, timeZone: "Asia/Seoul", accounts: []))
        mini.cloud.put(Data("{}".utf8), name: "00000000000000bb.json", isDataless: true, modifiedAt: old)

        let panel = mini.panel(await mini.refresh())

        #expect(panel.macTotalsLine?.text == "iCloud 동기화 · 다른 Mac 없음")
        #expect(mini.cloud.downloadRequests.isEmpty)
    }

    @Test func filesThatAreNotAnotherMacsLedgerAreNotAdded() async throws {
        air.claudeLogin(user: "user-1", organization: "org-1")
        air.claudeTokens(at: "2026-12-01T01:00:00Z", input: 10_000)
        mini.claudeLogin(user: "user-1", organization: "org-1")
        try air.turnOn()
        try mini.turnOn()
        _ = await air.refresh()
        let ledger = try #require(air.cloud.file(air.ledgerName))
        mini.cloud.put(ledger, name: air.macID + " 2.json")
        mini.cloud.put(ledger, name: "00000000000000cc.json")
        mini.cloud.put(Data("not json".utf8), name: "00000000000000dd.json")
        mini.cloud.put(Data(#"{"format":2}"#.utf8), name: "00000000000000ee.json")

        let panel = mini.panel(await mini.refresh())

        #expect(today(panel.row("claude")) == "0 $0.00")
        #expect(panel.macTotalsLine?.text == "iCloud 동기화 · 이름 모를 Mac 읽지 못함 · 이름 모를 Mac 앱 업데이트 필요")
    }

    static func idToken(user: String, workspace: String) -> String {
        func part(_ object: [String: Any]) -> String {
            try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let claims: [String: Any] = ["email": "me@example.com", "https://api.openai.com/auth": ["chatgpt_user_id": user, "chatgpt_account_id": workspace]]
        return part(["alg": "none"]) + "." + part(claims) + ".sig"
    }
}
