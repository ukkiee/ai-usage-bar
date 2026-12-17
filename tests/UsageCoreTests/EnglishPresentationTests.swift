import Foundation
import Testing
@testable import UsageCore

/// The English side of the screens' strings: which language is picked, and the
/// English sentences whose word order, plurals or lists differ from Korean.
/// Every other test reads the Korean default. Expected strings come from the
/// English terms chosen for the app, not from the code's output.
@Suite struct EnglishPresentationTests {
    static let gmt = TimeZone(identifier: "UTC")!
    /// 2026-12-01 00:00 UTC, a Tuesday.
    static let now = Date(timeIntervalSince1970: 1_796_083_200)

    func english<T>(_ body: () throws -> T) rethrows -> T {
        try AppLanguage.$override.withValue(.english, operation: body)
    }

    static func account(_ windows: [UsageWindow], provider: Provider = .claude, capturedAt: Date = now, problem: AccountProblem? = nil) -> AccountSnapshot {
        var account = AccountSnapshot(provider: provider, home: "/home/.claude", name: "claude", isDefault: true, problem: problem)
        account.reading = UsageReading(provider: provider, plan: "Max", windows: windows, capturedAt: capturedAt)
        return account
    }

    static func panel(_ accounts: [AccountSnapshot], lastRefreshAt: Date? = nil, at time: Date = now) -> PanelModel {
        PanelModel(snapshot: Snapshot(accounts: accounts, lastRefreshAt: lastRefreshAt), now: time, timeZone: gmt)
    }

    static func hasHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) || (0x3131...0x318E).contains($0.value) }
    }

    // MARK: Picking the language

    @Test(arguments: [
        (["ko-KR"], AppLanguage.korean),
        (["ko"], .korean),
        (["ja-JP", "ko-KR"], .english),
        (["en-US", "ko-KR"], .english),
        ([], .english),
    ])
    func onlyAKoreanFirstLanguageGivesKorean(preferred: [String], language: AppLanguage) {
        #expect(AppLanguage.from(preferredLanguages: preferred) == language)
    }

    // MARK: Moments

    @Test func resetsAndAgesReadInEnglishOrder() {
        func reset(_ id: String, after seconds: TimeInterval, style: ResetTimes = .automatic) -> String {
            ResetFormat.text(for: UsageWindow(id: id, used: 10, resetsAt: Self.now.addingTimeInterval(seconds)), now: Self.now, timeZone: Self.gmt, style: style)
        }
        english {
            #expect(reset(UsageWindow.sessionID, after: 2 * 3600 + 10 * 60) == "in 2h 10m")
            #expect(reset(UsageWindow.sessionID, after: 38 * 60) == "in 38m")
            #expect(reset(UsageWindow.sessionID, after: 30) == "soon")
            // 2026-12-07 03:59 UTC is a Monday.
            #expect(reset(UsageWindow.weeklyID, after: 6 * 86_400 + 3 * 3600 + 59 * 60) == "Mon 03:59")
            #expect(reset(UsageWindow.weeklyID, after: 5 * 86_400 + 18 * 3600, style: .timeLeft) == "in 5d 18h")
            #expect(reset(UsageWindow.weeklyID, after: 11 * 3600 + 10 * 60, style: .clockTime) == "Today 11:10")
            #expect(ResetFormat.age(17 * 60) == "17m ago")
            #expect(ResetFormat.age(2 * 3600) == "2h ago")
            #expect(ResetFormat.age(3 * 86_400) == "3d ago")
            #expect(ResetFormat.age(60, spoken: true) == "1 minute ago")
        }
    }

    // MARK: Panel lines

    @Test func theWarningLineAndTheRefreshStatusPutTheAgeAfterTheirWord() {
        let expired = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 28)], capturedAt: Self.now.addingTimeInterval(-16 * 60), problem: .loginExpired)
        english {
            #expect(Self.panel([expired]).accounts.first?.warning?.text == "From 16m ago · Login expired")
            #expect(Self.panel([]).footer.status == "")
            #expect(Self.panel([], lastRefreshAt: Self.now.addingTimeInterval(-4 * 60)).footer.status == "Updated 4m ago")
            #expect(Self.panel([], lastRefreshAt: Self.now.addingTimeInterval(-20)).footer.status == "Updated just now")
        }
    }

    @Test func voiceOverSpellsTheWindowOut() {
        let reset = Self.now.addingTimeInterval(6 * 86_400 + 3 * 3600 + 59 * 60)
        let account = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 28, resetsAt: reset)])
        english {
            #expect(Self.panel([account]).accounts.first?.windows.first?.accessibilityLabel == "Weekly, 72% left, resets Mon 03:59")
            #expect(MenuBarAccessibility.label(snapshot: Snapshot(accounts: [account]), now: Self.now) == "AI usage, claude weekly 72% left")
        }
    }

    // MARK: Codex length Windows

    @Test func aLengthWindowSavedWithItsKoreanNameIsDrawnInEnglish() {
        let saved = UsageWindow(id: UsageWindow.lengthID(172_800), label: "2일", used: 30)
        let rows = english { Self.panel([Self.account([saved], provider: .codex)]).accounts.first?.windows }
        #expect(rows?.first?.name == "2-day")
        #expect(rows?.first?.accessibilityLabel.hasPrefix("2-day, ") == true)
    }

    // MARK: Reset Credits

    static func row(provider: Provider = .claude, clears: [String]? = nil, expiresIn: TimeInterval) -> PanelResetCreditRow {
        let item = ResetCreditItem(id: "c1", kind: .weekly, expiresAt: now.addingTimeInterval(expiresIn), clears: clears)
        var row = PanelResetCreditRow(item: item, target: .init(account: "claude", service: provider, owner: nil, login: nil, credit: item.id, requestID: nil), accountName: "claude", provider: provider, claiming: nil, timeZone: gmt)
        row.number(1, now: now, timeZone: gmt)
        return row
    }

    @Test func theConfirmationAsksInEnglishOrder() {
        let row = english { Self.row(provider: .codex, expiresIn: 86_400) }
        #expect(row.confirmTitle == "Reset claude's limits now?")
        #expect(row.confirmMessage == "This refills the 5-hour and weekly limits now. It can't be undone.")
    }

    @Test func aRowNamesItsExpiryAndTimeLeft() {
        let row = english { Self.row(expiresIn: 8 * 86_400 + 5 * 3600) }
        #expect(row.expiryText == "Until Dec 9, 05:00")
        #expect(row.timeLeftText == "8d 5h")
        #expect(row.accessibilityLabel == "1, Weekly reset, Until Dec 9, 05:00, 8 days 5 hours left")
        let soon = english { Self.row(expiresIn: 30) }
        #expect(soon.timeLeftText == "soon")
        #expect(soon.accessibilityLabel.hasSuffix(", expires soon"))
    }

    @Test func theLimitsAGrantRefillsAreListedAsEnglishDoes() {
        func refills(_ clears: [String]?) -> String {
            english { PanelResetCreditRow.refills(provider: .claude, clears: clears) }
        }
        #expect(refills(["seven_day"]) == "the weekly limit")
        #expect(refills(["seven_day", "five_hour"]) == "the 5-hour and weekly limits")
        #expect(refills(["five_hour", "seven_day", "seven_day_overage_included"]) == "the 5-hour, weekly and Fable limits")
        #expect(refills(["five_hour", "something_new"]) == "the usage limits")
        #expect(refills(nil) == "the usage limits")
    }

    @Test func theChipCountsWithoutKoreanCounters() {
        english {
            #expect(PanelResetCredits.chipName(count: 2) == "2 available")
            #expect(PanelResetCredits.chipName(count: 0) == "None")
            #expect(PanelResetCredits.spokenName(count: 2) == "Reset credits, 2 available")
        }
    }

    // MARK: Login Sync

    @Test(arguments: [
        (LoginSyncStanding.shared(macs: ["Air"], behind: 0), "Syncing with 1 other Mac."),
        (.shared(macs: ["Air", "mini"], behind: 0), "Syncing with 2 other Macs."),
        (.shared(macs: ["Air", "mini", "Studio"], behind: 1), "Waiting for 1 other Mac to take the new login."),
        (.shared(macs: ["Air", "mini", "Studio"], behind: 2), "Waiting for 2 other Macs to take the new login."),
    ])
    func otherMacsAreCountedWithPlurals(standing: LoginSyncStanding, status: String) {
        let sync = english { SettingsAccountLoginSync(standing: standing, synced: true) }
        #expect(sync.status == status)
    }

    @Test func theLinesWithoutSyncAreEnglish() {
        // 2026-12-20 14:10 UTC: Codex renews five minutes before.
        let expiry = Date(timeIntervalSince1970: 1_797_775_800)
        let texts = english {
            [
                SettingsAccountLoginSync(standing: .shared(macs: ["Air"], behind: 0), synced: false).status,
                SettingsAccountLoginSync(standing: .shared(macs: ["Air", "mini"], behind: 0), synced: false).status,
                SettingsAccountLoginSync(standing: .behind(macID: "m", macName: "Air"), synced: false,
                                         takeBy: expiry.addingTimeInterval(-CodexTokenRefresh.codexMargin), timeZone: Self.gmt).status,
                SettingsAccountLoginSync(standing: .shared(macs: ["Air", "mini"], behind: 0), synced: true, outdated: ["mini"]).status,
            ]
        }
        #expect(texts == [
            "Air has this login too. Turn on Sync in Settings.",
            "2 other Macs have this login too. Turn on Sync in Settings.",
            "To take the login Air renewed, turn on Sync in Settings. If it isn't taken by Dec 20, 14:05, the login can end.",
            "Update the app on mini. Until then the login isn't renewed early.",
        ])
    }

    @Test func theICloudSyncCardNamesTheFingerprintsInEnglish() {
        english {
            #expect(SettingsMacTotals.confirmDetails == [
                "Uploaded: token counts, Mac name, app version, whether it's a laptop, Codex login fingerprints (one-way hashes)",
                "Never uploaded: logins (except encrypted ones passed between Macs that sync them), emails, prompts, paths",
            ])
        }
    }

    @Test func theSyncBlockIsEnglish() {
        english {
            #expect(SettingsLoginSync.sameLogin(["Air"]) == "Air has the same login. Sync to keep it from ending.")
            #expect(SettingsLoginSync.sameLogin(["Air", "mini"]) == "2 other Macs have the same login. Sync to keep it from ending.")
            #expect(SettingsLoginSync.SyncButton.sync.title == "Sync")
            #expect(SettingsLoginSync.SyncButton.stopSyncing.title == "Stop Syncing")
            #expect(SettingsLoginSync.copyAgainThere(["Air"]) == "Can't hand the login to Air. Copy this Mac's auth.json there again.")
            #expect(SettingsLoginSync.copyAgainThere(["Air"], account: "codex-work") == "Can't hand the codex-work login to Air. Copy codex-work's auth.json from this Mac there again.")
            #expect(SettingsLoginSync.footer == "A copy on a device without this app can't be protected. Remove auth.json there.")
            #expect(SettingsAccountLoginSync(standing: .rewound, synced: true).status
                == "This Mac's login went back to an old one. Copy auth.json here again from a Mac with the newer login, or run codex login again if none has it.")
        }
    }

    // MARK: No Korean left

    /// Swapped `localized` arguments or a string missed on the way would put
    /// Korean on an English screen; every string a model holds is in its description.
    @Test func anEnglishPanelHoldsNoKorean() {
        let reset = Self.now.addingTimeInterval(3 * 3600)
        var stale = Self.account([
            UsageWindow(id: UsageWindow.sessionID, used: 40, resetsAt: reset),
            UsageWindow(id: UsageWindow.weeklyID, used: 28, resetsAt: reset),
            UsageWindow(id: UsageWindow.lengthID(90 * 60), label: "90분", used: 5),
        ], provider: .codex, capturedAt: Self.now.addingTimeInterval(-3 * 3600), problem: .connectionFailed)
        stale.resetCredits = 1
        stale.resetCreditList.items = [ResetCreditItem(id: "c1", kind: .full, expiresAt: Self.now.addingTimeInterval(40 * 86_400))]
        let expired = Self.account([UsageWindow(id: UsageWindow.weeklyID, used: 90)], problem: .loginExpired)
        let texts = english {
            [
                String(describing: Self.panel([stale, expired], lastRefreshAt: Self.now.addingTimeInterval(-120))),
                String(describing: Self.panel([])),
                MenuBarAccessibility.label(snapshot: Snapshot(accounts: [stale, expired]), now: Self.now, usageShown: .used),
                String(describing: SettingsAccountLoginSync(standing: .behind(macID: "m", macName: "Desk"), synced: true)),
                String(describing: SettingsAccountLoginSync(standing: .split, synced: true)),
                String(describing: SettingsAccountLoginSync(standing: .shared(macs: ["Air"], behind: 0), synced: false)),
                String(describing: SettingsAccountLoginSync(standing: .behind(macID: "m", macName: "Air"), synced: false, takeBy: Self.now, timeZone: Self.gmt)),
                String(describing: SettingsAccountLoginSync(standing: .behind(macID: "m", macName: "Air"), synced: false)),
                String(describing: SettingsLoginSync(macTotals: true, syncOn: true, state: LoginSyncState(status: .ready, peers: [LoginSyncPeer(name: "Air", knowsChain: false)]), accounts: [])),
                SettingsLoginSync.title, SettingsLoginSync.footer, SettingsLoginSync.notSavedText,
                SettingsLoginSync.sameLogin(["Air"]), SettingsLoginSync.sameLogin(["Air", "mini"]), SettingsLoginSync.updateApp(["Air"]),
                SettingsLoginSync.copyAgainThere(["Air"]), String(describing: SettingsAccountLoginSync(standing: .rewound, synced: true)),
                SettingsLoginSync.SyncButton.sync.title, SettingsLoginSync.SyncButton.stopSyncing.title,
                AddAccountScreens.servicesGuide, AddAccountScreens.nameTitle(.codex),
                PanelTokenTable.title, PanelTokenTable.columns.joined(), PanelFooter.refreshName,
            ] + ResetClaimOutcome.allOutcomes.compactMap { PanelResetCredits.text($0, at: Self.now, now: Self.now) }
        }
        for text in texts {
            #expect(!Self.hasHangul(text), "\(text)")
        }
    }
}

extension ResetClaimOutcome {
    static var allOutcomes: [ResetClaimOutcome] {
        [.claimed, .nothingToReset, .noLongerAvailable, .otherFirst, .notNow, .unknown, .forbidden, .notSent, .alreadySettled, .pending, .loginExpired]
    }
}
