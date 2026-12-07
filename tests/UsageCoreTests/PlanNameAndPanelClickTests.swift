import Foundation
import Testing
@testable import UsageCore

/// The Plan chip: a reading saved before the rename under its current name, a
/// plan read now as the parser spelled it (spec 4.4 Plan, AC-8, AC-9, AC-15),
/// and what a click does while the panel is open
/// (spec 4.15 "한도 재설정" chip, AC-14, AC-39).
/// Not covered here: that the app's event monitor follows `PanelClick`;
/// `PanelController.route` maps the event's window to a place and is
/// checked by an offscreen probe, not by this target, which has no AppKit.
@Suite struct PlanNameAndPanelClickTests {
    // MARK: Plan names saved before the rename

    /// One stored reading as the version before the rename wrote it: no `planNames`.
    static func savedBeforeTheRename(_ provider: Provider, plan: String, at now: Date) -> [String: Any] {
        ["provider": provider.rawValue, "plan": plan, "windows": [["id": UsageWindow.weeklyID, "label": "", "used": 23]], "capturedAt": now.timeIntervalSince1970]
    }

    /// A reading saved by the version before the rename comes back from the
    /// state file with its old name and stays until a read succeeds.
    @Test func restoringOldReadingsShowsCurrentPlanNames() async throws {
        let machine = FakeMachine()
        machine.makeClaudeHome(fileCredential: Claude.oauth())
        machine.makeCodexAccount(".codex", token: "fixture", accountID: "fixture")
        let now = machine.clock.now()
        let store = ReadingStore(environment: machine.environment)
        try KeyedRecords.write([
            machine.claudeHome: Self.savedBeforeTheRename(.claude, plan: "Max 20x", at: now),
            machine.home + "/.codex": Self.savedBeforeTheRename(.codex, plan: "Pro 5x", at: now),
        ], to: store.path, files: machine.environment.files)
        let restored = await UsageEngine(environment: machine.environment).restore()
        let panel = PanelModel(snapshot: restored, now: now, timeZone: PanelModelTests.seoul)
        #expect(panel.accounts.compactMap(\.plan) == ["Ultra", "Pro 100"])
    }

    /// An unknown tier read now keeps the parser's spelling even where it
    /// matches an old name (Claude "max 20x", Codex "pro 5x"), on the chip
    /// and again after a restart reads it back from the state file.
    @Test func aPlanReadNowKeepsItsSpellingAcrossARestart() async throws {
        let machine = FakeMachine()
        var credentials = Claude.oauth()
        credentials["rateLimitTier"] = "max 20x"
        machine.makeClaudeHome()
        machine.keychainCredential(credentials)
        machine.makeCodexAccount(".codex", token: "fixture", accountID: "fixture")
        machine.http.reply(to: Claude.usageURL, body: Fixture.body(ClaudeResponseTests.live))
        machine.http.reply(to: Codex.usageURL, body: Fixture.body(CodexUsageTests.answer(plan: "pro 5x")))
        let now = machine.clock.now()

        let read = await UsageEngine(environment: machine.environment).refresh()
        let restarted = await UsageEngine(environment: machine.environment).restore()

        #expect(read.accounts.compactMap(\.reading?.plan).sorted() == ["Max 20x", "Pro 5x"])
        for snapshot in [read, restarted] {
            let panel = PanelModel(snapshot: snapshot, now: now, timeZone: PanelModelTests.seoul)
            #expect(panel.accounts.compactMap(\.plan).sorted() == ["Max 20x", "Pro 5x"])
        }
    }

    @Test(arguments: [
        (Provider.claude, "Max 20x", "Ultra"),
        (.claude, "Max 5x", "Max"),
        (.codex, "Pro 20x", "Pro 200"),
        (.codex, "Pro 5x", "Pro 100"),
        // Each Provider's old names only: another's, and current names, stay.
        (.codex, "Max 20x", "Max 20x"),
        (.claude, "Pro 5x", "Pro 5x"),
        (.claude, "Ultra", "Ultra"),
        (.codex, "Pro 200", "Pro 200"),
        (.claude, "Future_enterprise", "Future_enterprise"),
    ] as [(Provider, String, String)])
    func aReadingSavedBeforeTheRenameTakesTheCurrentName(provider: Provider, saved: String, shown: String) throws {
        let data = try JSONSerialization.data(withJSONObject: Self.savedBeforeTheRename(provider, plan: saved, at: Date(timeIntervalSince1970: 0)))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        #expect(try decoder.decode(UsageReading.self, from: data).plan == shown)
    }

    /// A reading saved now is read back as it was saved, old-looking name or not.
    @Test(arguments: [(Provider.claude, "Max 20x"), (.codex, "Pro 5x"), (.claude, "Ultra")] as [(Provider, String)])
    func aReadingSavedNowIsReadBackAsSaved(provider: Provider, plan: String) throws {
        let reading = UsageReading(provider: provider, plan: plan, windows: [], capturedAt: Date(timeIntervalSince1970: 0))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        #expect(try decoder.decode(UsageReading.self, from: encoder.encode(reading)) == reading)
    }

    // MARK: Clicks while the panel is open

    /// The first click off an open popover anywhere in the panel (empty space,
    /// 종료, 설정, 새로 고침, another chip) only closes the popover: the click
    /// is not delivered, so nothing under it acts.
    @Test func aClickInThePanelOffTheOpenPopoverOnlyClosesIt() {
        #expect(PanelClick.inPanel.outcome(popoverOpen: true) == .closePopoverOnly)
    }

    /// With no popover up, the same click reaches its button: the second click
    /// after a popover closed does what it always does.
    @Test func aClickInThePanelWithNoPopoverReachesWhatItLandsOn() {
        #expect(PanelClick.inPanel.outcome(popoverOpen: false) == .deliver)
    }

    @Test(arguments: [true, false])
    func theRestOfTheClickRulesHoldWhetherAPopoverIsUp(popoverOpen: Bool) {
        #expect(PanelClick.inPopover.outcome(popoverOpen: popoverOpen) == .deliver)
        #expect(PanelClick.onItem.outcome(popoverOpen: popoverOpen) == .deliver)
        #expect(PanelClick.outside.outcome(popoverOpen: popoverOpen) == .closePanel)
        if popoverOpen { #expect(PanelClick.onOpenChip.outcome(popoverOpen: true) == .deliver) }
    }
}
