import Foundation
import UsageCore

/// One picture to draw, dark and light: a panel, menu-bar or settings
/// picture, as listed in `RenderState.all`.
struct RenderState {
    enum Content {
        /// `popover`: the Account whose Reset Credit popover is up.
        /// `updates`: the update line's state.
        case panel(Snapshot, background: PanelBackground = .glassStandIn, maxHeight: CGFloat = .infinity, chartUnit: ChartUnit = .cost, chartHover: String? = nil, display: PanelDisplay = PanelDisplay(), popover: String? = nil, updates: UpdateStatus = UpdateStatus())
        /// A screen past the usage screen, in the panel's frame, drawn in a
        /// window offscreen.
        case screen(Screen)
        /// Rows of Menu-Bar Items; a snapshot with no Account shown draws the app icon.
        /// `updates`: the update line's state, which sets the update badge.
        /// `zoom`: drawn this many times larger, to see the badge's pixels.
        case menuBar([Snapshot], usageShown: UsageShown = .left, updates: UpdateStatus = UpdateStatus(), zoom: CGFloat = 1)
    }

    enum Screen {
        /// `confirmingMacTotals`: "iCloud Sync" turned on and asking first.
        case settings(SettingsModel, confirmingMacTotals: Bool = false)
        /// The settings screen while a row is dragged by its ≡ handle.
        case settingsDragging(SettingsModel, AccountDrag, background: PanelBackground = .glassStandIn)
        /// One Account's screen, by its row.
        case account(SettingsAccountRow)
        /// An Account screen with its "Remove Account" confirmation up.
        /// `background`: the pre-26 material can be forced in place of the glass stand-in.
        /// `removing`: "Remove" pressed, the sign-out under way.
        case accountRemoving(SettingsAccountRow, RemovalConfirmation, removing: Bool = false, failure: String? = nil, background: PanelBackground = .glassStandIn)
        /// An Account screen whose removal ended as `RemovalResult` says: its
        /// line, and "Remove Without Signing Out" after a failed sign-out.
        case accountRemovalEnded(SettingsAccountRow, RemovalConfirmation, RemovalResult, background: PanelBackground = .glassStandIn)
        /// "Add Account"'s service list.
        case addAccountServices(folderRefusal: String? = nil)
        /// "Add Account"'s name screen.
        case addAccountName(AddAccountSheet)
        /// A login screen (new Account or "Sign In Again"), drawn without a header.
        case login(LoginScreen, AddAccountSheet)    }

    let number: Int
    let slug: String
    let content: Content

    var fileStem: String { String(format: "%02d-", number) + slug }
}

enum Fixed {
    static let timeZone = TimeZone(identifier: "Asia/Seoul")!

    static func seoul(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)!
    }

    /// Tuesday 2026-12-01 09:00 in Seoul.
    static let now = seoul("2026-12-01 09:00")

    static func minutes(_ value: Double) -> Date { now.addingTimeInterval(value * 60) }

    struct Window {
        let id: String
        let label: String
        let left: Double
        let reset: Date?

        static func session(_ left: Double, _ reset: Date?) -> Window { Window(id: UsageWindow.sessionID, label: "", left: left, reset: reset) }
        static func weekly(_ left: Double, _ reset: Date?) -> Window { Window(id: UsageWindow.weeklyID, label: "", left: left, reset: reset) }
        static func model(_ name: String, _ left: Double, _ reset: Date?) -> Window { Window(id: UsageWindow.modelScopedID(name), label: name, left: left, reset: reset) }
    }

    static func account(
        _ provider: Provider, _ name: String, badge: String? = nil, email: String?, plan: String,
        _ windows: [Window], credits: Int? = nil, capturedMinutesAgo: Double = 2,
        problem: AccountProblem? = nil, read: Bool = true
    ) -> AccountSnapshot {
        var account = AccountSnapshot(provider: provider, home: "/fixed/." + name, name: name, isDefault: badge == nil, problem: problem)
        account.badge = badge
        account.email = email
        guard read else { return account }
        account.reading = UsageReading(
            provider: provider, plan: plan,
            windows: windows.map { UsageWindow(id: $0.id, label: $0.label, used: 100 - $0.left, resetsAt: $0.reset) },
            capturedAt: minutes(-capturedMinutesAgo)
        )
        account.resetCredits = credits
        return account
    }

    /// The four example Accounts, all fresh.
    static func four(read: Bool = true) -> [AccountSnapshot] {
        [
            account(.claude, "claude", email: "me@example.com", plan: "Ultra", [
                .session(64, minutes(130)), .weekly(72, seoul("2026-12-07 03:59")), .model("Fable", 100, seoul("2026-12-07 04:00")),
            ], read: read),
            account(.claude, "claude-sub", badge: "S", email: "sub@example.com", plan: "Max", [
                .session(0, minutes(38)), .weekly(8, seoul("2026-12-03 06:59")),
            ], read: read),
            account(.codex, "codex", email: read ? "me@example.com" : nil, plan: "Pro 200", [
                .session(88, minutes(242)), .weekly(41, seoul("2026-12-05 09:00")),
            ], credits: 2, read: read),
            account(.codex, "codex-work", badge: "W", email: read ? "work@example.com" : nil, plan: "Business", [
                .session(42, minutes(65)), .weekly(18, seoul("2026-12-04 11:20")),
            ], credits: 0, read: read),
        ]
    }

    /// `tokens` nil: the first read of the logs has not ended.
    static func snapshot(_ accounts: [AccountSnapshot], isRefreshing: Bool = false, tokens: TokenLedger? = ledger(), isReadingTokens: Bool = false) -> Snapshot {
        Snapshot(
            accounts: accounts, isRefreshing: isRefreshing, lastRefreshAt: isRefreshing ? nil : minutes(-2),
            tokenLedger: tokens, isReadingTokenLedger: isReadingTokens, priceTable: prices
        )
    }

    /// The measured prices of the two models the ledger uses.
    static let prices = PriceTable(json: Data(#"""
        {"claude-opus-5-5": {"input_cost_per_token": 4e-6, "output_cost_per_token": 2e-5, "cache_read_input_token_cost": 2e-7,
                             "cache_creation_input_token_cost": 5e-6, "cache_creation_input_token_cost_above_1hr": 8e-6},
         "gpt-6.2-astra": {"input_cost_per_token": 8e-6, "output_cost_per_token": 4e-5, "cache_read_input_token_cost": 4e-7,
                           "cache_creation_input_token_cost": 1e-5}}
        """#.utf8))

    /// 30 days of tokens for the four Accounts, lighter at weekends. `unpriced`
    /// adds codex-auto-review lines to codex.
    static func ledger(unpriced: Bool = false) -> TokenLedger {
        let today = LedgerDay(now, timeZone: timeZone)
        let accounts: [(name: String, model: String, scale: Double)] = [
            ("claude", "claude-opus-5-5", 1.0), ("claude-sub", "claude-opus-5-5", 0.5),
            ("codex", "gpt-6.2-astra", 0.4), ("codex-work", "gpt-6.2-astra", 0.12),
        ]
        var rows: [LedgerKey: TokenCounts] = [:]
        for offset in 0..<30 {
            let day = today.adding(days: offset - 29)
            let weekday = Calendar(identifier: .gregorian).component(.weekday, from: seoul(String(format: "%04d-%02d-%02d 12:00", day.year, day.month, day.day)))
            let weekend = weekday == 1 || weekday == 7 ? 0.35 : 1.0
            for (index, account) in accounts.enumerated() {
                let share = account.scale * weekend * (0.45 + 0.55 * abs(sin(Double(offset) * 0.63 + Double(index) * 1.7)))
                let read = Int(9_000_000 * share), input = Int(1_200_000 * share), output = Int(300_000 * share)
                rows[LedgerKey(account: "/fixed/." + account.name, day: day, model: account.model)] = TokenCounts(
                    input: input, output: output, cacheRead: read, cacheWrite5m: 0, cacheWrite1h: 0,
                    tokenUsage: input + output + read
                )
                if unpriced, account.name == "codex" {
                    let review = Int(800_000 * share)
                    rows[LedgerKey(account: "/fixed/.codex", day: day, model: "codex-auto-review")] = TokenCounts(
                        input: review, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: review
                    )
                }
            }
        }
        return TokenLedger(today: today, rows: rows)
    }

    static func eight() -> [AccountSnapshot] {
        let extra = [("claude-team", "T"), ("claude-lab", "L")].map { name, badge in
            account(.claude, name, badge: badge, email: name + "@example.com", plan: "Team", [
                .session(55, minutes(170)), .weekly(33, seoul("2026-12-06 22:00")),
            ])
        } + [("codex-side", "D"), ("codex-test", "E")].map { name, badge in
            account(.codex, name, badge: badge, email: name + "@example.com", plan: "Plus", [
                .session(91, minutes(12)), .weekly(64, seoul("2026-12-02 18:30")),
            ], credits: 1)
        }
        let four = four()
        return Array(four[0...1]) + Array(extra[0...1]) + Array(four[2...3]) + Array(extra[2...3])
    }
}

extension RenderState {
    static let all: [RenderState] = {
        var staleExpired = Fixed.four()
        staleExpired[3].reading?.capturedAt = Fixed.minutes(-17)
        staleExpired[3].problem = .loginExpired

        var unreachable = Fixed.four()
        unreachable[1].reading?.capturedAt = Fixed.minutes(-17)
        unreachable[1].problem = .connectionFailed

        var hidden = Fixed.four()
        for index in hidden.indices { hidden[index].isHidden = true }

        var stale = [Fixed.four()[0]]
        stale[0].reading?.capturedAt = Fixed.minutes(-17)
        let noWeekly = [Fixed.account(.codex, "codex", email: nil, plan: "Pro 200", [], read: false)]

        // A model name wider than every logo and the other Window names: every
        // block's names and bars move right with it.
        var longModel = Fixed.four()
        longModel[2].reading?.windows.append(UsageWindow(
            id: UsageWindow.modelScopedID("GPT-5.3-Codex-Spark"), label: "GPT-5.3-Codex-Spark", used: 45,
            resetsAt: Fixed.seoul("2026-12-05 09:00")
        ))

        // "Sign In Again" for claude, started: the link read, then the CLI asking
        // for the code again after reading one.
        var reloginRunning = AddAccountScreens.relogin(Fixed.four()[0], homeDirectory: "/fixed", commandFound: true)
        reloginRunning.phase = .running
        func reloginScreen(asksCodeAgain: Bool) -> LoginScreen {
            var screen = Fixed.loginScreen(.claude, asksCodeAgain: asksCodeAgain)
            screen.title = Fixed.four()[0].name + " 다시 로그인"
            return screen
        }

        return [
            RenderState(number: 1, slug: "normal-four", content: .panel(Fixed.snapshot(Fixed.four()))),
            RenderState(number: 2, slug: "before-first-reading", content: .panel(Fixed.snapshot(Fixed.four(read: false), isRefreshing: true, tokens: nil, isReadingTokens: true))),
            RenderState(number: 3, slug: "stale-login-expired", content: .panel(Fixed.snapshot(staleExpired))),
            RenderState(number: 4, slug: "stale-connection-failed", content: .panel(Fixed.snapshot(unreachable))),
            RenderState(number: 6, slug: "one-account", content: .panel(Fixed.snapshot([Fixed.four()[0]]))),
            // Only 5-hour and Weekly under logos with an email: the Window names, not
            // the logo, set the left column.
            RenderState(number: 6, slug: "codex-only", content: .panel(Fixed.snapshot(Array(Fixed.four()[2...])))),
            RenderState(number: 7, slug: "all-hidden", content: .panel(Fixed.snapshot(hidden))),
            RenderState(number: 8, slug: "no-account", content: .panel(Fixed.snapshot([]))),
            // A 768-point-high visible area: the panel may take 756 of it.
            RenderState(number: 10, slug: "eight-accounts-scroll", content: .panel(Fixed.snapshot(Fixed.eight()), maxHeight: 756)),
            RenderState(number: 13, slug: "pre-26-material", content: .panel(Fixed.snapshot(Fixed.four()), background: .material)),
            RenderState(number: 14, slug: "menu-bar", content: .menuBar([
                Fixed.snapshot(Fixed.four()),
                Fixed.snapshot(stale),
                Fixed.snapshot(staleExpired),
                Fixed.snapshot(noWeekly),
                Fixed.snapshot([]),
            ])),
            // The update badge: on the first logo's free corner, moved up past an
            // Account Badge, and on the app icon alone.
            RenderState(number: 14, slug: "menu-bar-update", content: .menuBar([
                Fixed.snapshot(Fixed.four()),
                Fixed.snapshot(Array(Fixed.four()[1...])),
                Fixed.snapshot([]),
            ], updates: UpdateStatus(notice: Fixed.release()))),
            RenderState(number: 14, slug: "menu-bar-update-zoomed", content: .menuBar([
                Fixed.snapshot([Fixed.four()[0]]),
                Fixed.snapshot([Fixed.four()[1]]),
                Fixed.snapshot([]),
            ], updates: UpdateStatus(notice: Fixed.release()), zoom: 8)),
            RenderState(number: 14, slug: "menu-bar-used", content: .menuBar([
                Fixed.snapshot(Fixed.four()),
                Fixed.snapshot(stale),
                Fixed.snapshot(noWeekly),
            ], usageShown: .used)),
            RenderState(number: 1, slug: "normal-four-used-clock-time", content: .panel(Fixed.snapshot(Fixed.four()), display: PanelDisplay(usageShown: .used, resetTimes: .clockTime))),
            RenderState(number: 1, slug: "normal-four-time-left", content: .panel(Fixed.snapshot(Fixed.four()), display: PanelDisplay(resetTimes: .timeLeft))),
            RenderState(number: 1, slug: "normal-four-used-time-left", content: .panel(Fixed.snapshot(Fixed.four()), display: PanelDisplay(usageShown: .used, resetTimes: .timeLeft))),
            RenderState(number: 1, slug: "normal-four-email-off", content: .panel(Fixed.snapshot(Fixed.four()), display: PanelDisplay(email: false))),
            RenderState(number: 1, slug: "long-model-name", content: .panel(Fixed.snapshot(longModel))),
            RenderState(number: 1, slug: "long-model-name-used-time-left", content: .panel(Fixed.snapshot(longModel), display: PanelDisplay(usageShown: .used, resetTimes: .timeLeft))),
            RenderState(number: 5, slug: "unpriced-model-footnote", content: .panel(Fixed.snapshot(Fixed.four(), tokens: Fixed.ledger(unpriced: true)))),
            RenderState(number: 9, slug: "reading-token-logs", content: .panel(Fixed.snapshot(Fixed.four(), tokens: nil, isReadingTokens: true))),
            RenderState(number: 12, slug: "chart-tokens", content: .panel(Fixed.snapshot(Fixed.four()), chartUnit: .tokens, chartHover: "2026-11-23")),
            RenderState(number: 11, slug: "display-all-off", content: .panel(Fixed.snapshot(staleExpired), display: PanelDisplay(
                tokenTable: false, chart: false, email: false
            ))),
            RenderState(number: 15, slug: "settings", content: .screen(.settings(Fixed.settings()))),
            RenderState(number: 15, slug: "settings-dragging-card-second", content: .screen(.settingsDragging(Fixed.settings(), Fixed.dragThirdRowToSecond(Fixed.settings())))),
            RenderState(number: 15, slug: "settings-dragging-card-second-material", content: .screen(.settingsDragging(Fixed.settings(), Fixed.dragThirdRowToSecond(Fixed.settings()), background: .material))),
            RenderState(number: 15, slug: "settings-dragging-list-changed", content: .screen(.settingsDragging(Fixed.settings(), Fixed.dragThirdRowToSecondBeforeLastWasFound(Fixed.settings())))),
            RenderState(number: 15, slug: "settings-display-chart-off", content: .screen(.settings(Fixed.settings(display: PanelDisplay(chart: false))))),
            RenderState(number: 15, slug: "settings-display-used-clock-time", content: .screen(.settings(Fixed.settings(display: PanelDisplay(usageShown: .used, resetTimes: .clockTime))))),
            RenderState(number: 15, slug: "account-claude-fable", content: .screen(.account(Fixed.settings().accounts[0]))),
            RenderState(number: 15, slug: "account-claude-fable-off", content: .screen(.account(Fixed.settings(fableOff: true).accounts[0]))),
            RenderState(number: 15, slug: "account-login-expired", content: .screen(.account(Fixed.settings().accounts[3]))),
            RenderState(number: 15, slug: "account-copy-added-by-hand", content: .screen(.account(Fixed.settings(addedByHand: true).accounts[4]))),
            RenderState(number: 15, slug: "account-remove-button", content: .screen(.account(Fixed.settings().accounts[1]))),
            RenderState(number: 15, slug: "account-remove-confirm-claude", content: .screen(.accountRemoving(Fixed.settings().accounts[1], Fixed.removal(Fixed.settings().accounts[1])))),
            RenderState(number: 15, slug: "account-remove-confirm-linked", content: .screen(.accountRemoving(Fixed.settings().accounts[3], Fixed.removal(Fixed.settings().accounts[3], lock: RemovalConfirmation.linkedNote)))),
            RenderState(number: 15, slug: "account-remove-confirm-outside-home", content: .screen(.accountRemoving(Fixed.settings().accounts[3], Fixed.removal(Fixed.settings().accounts[3], lock: RemovalConfirmation.outsideHomeNote)))),
            RenderState(number: 15, slug: "account-remove-confirm-copy", content: .screen(.accountRemoving(Fixed.settings().accounts[4], Fixed.removal(Fixed.settings().accounts[4])))),
            RenderState(number: 15, slug: "account-remove-confirm-copy-linked", content: .screen(.accountRemoving(Fixed.settings().accounts[4], Fixed.removal(Fixed.settings().accounts[4], lock: RemovalConfirmation.linkedNote)))),
            RenderState(number: 15, slug: "account-remove-confirm-copy-material", content: .screen(.accountRemoving(Fixed.settings().accounts[4], Fixed.removal(Fixed.settings().accounts[4]), background: .material))),
            RenderState(number: 15, slug: "account-remove-confirm-material", content: .screen(.accountRemoving(Fixed.settings().accounts[1], Fixed.removal(Fixed.settings().accounts[1]), background: .material))),
            RenderState(number: 15, slug: "account-remove-signing-out", content: .screen(.accountRemoving(Fixed.settings().accounts[1], Fixed.removal(Fixed.settings().accounts[1]), removing: true))),
            RenderState(number: 15, slug: "account-remove-sign-out-failed", content: .screen(.accountRemovalEnded(Fixed.settings().accounts[1], Fixed.removal(Fixed.settings().accounts[1]), .signOutFailed(.exitCode(1))))),
            RenderState(number: 15, slug: "account-remove-sign-out-failed-material", content: .screen(.accountRemovalEnded(Fixed.settings().accounts[1], Fixed.removal(Fixed.settings().accounts[1]), .signOutFailed(.timedOut), background: .material))),
            RenderState(number: 15, slug: "account-remove-signed-out-not-moved", content: .screen(.accountRemovalEnded(Fixed.settings().accounts[1], Fixed.removal(Fixed.settings().accounts[1]), .signedOutNotMoved))),
            RenderState(number: 15, slug: "account-remove-signed-out-not-moved-material", content: .screen(.accountRemovalEnded(Fixed.settings().accounts[1], Fixed.removal(Fixed.settings().accounts[1]), .signedOutNotMoved, background: .material))),
            RenderState(number: 15, slug: "account-remove-trash-failed", content: .screen(.accountRemoving(Fixed.settings().accounts[1], Fixed.removal(Fixed.settings().accounts[1]), failure: RemovalConfirmation.trashFailed))),
            RenderState(number: 15, slug: "add-account", content: .screen(.addAccountServices())),
            RenderState(number: 15, slug: "add-account-folder-refused", content: .screen(.addAccountServices(folderRefusal: "이미 목록에 있는 폴더예요"))),
            RenderState(number: 15, slug: "add-account-name", content: .screen(.addAccountName(Fixed.addSheet(name: "2")))),
            RenderState(number: 15, slug: "add-account-name-error", content: .screen(.addAccountName(Fixed.addSheet(name: "work 2", problem: AddAccountSheet.nameRule)))),
            RenderState(number: 15, slug: "add-account-cli-missing", content: .screen(.addAccountName(Fixed.addSheet(.codex, name: "2", problem: AddAccountSheet.commandMissing(.codex))))),
            RenderState(number: 15, slug: "add-account-name-clearing", content: .screen(.addAccountName(Fixed.addSheet(name: "2", phase: .clearingLeftoverLogin)))),
            RenderState(number: 15, slug: "add-account-name-clearing-failed", content: .screen(.addAccountName(Fixed.addSheet(name: "2", phase: .failed(AddAccountSheet.leftoverNotCleared))))),
            RenderState(number: 15, slug: "login-claude-before-link", content: .screen(.login(LoginScreen(provider: .claude), Fixed.addSheet(name: "2", phase: .running)))),
            RenderState(number: 15, slug: "login-claude-link", content: .screen(.login(Fixed.loginScreen(.claude, code: "abc#xyz"), Fixed.addSheet(name: "2", phase: .running)))),
            RenderState(number: 15, slug: "login-claude-code-again", content: .screen(.login(Fixed.loginScreen(.claude, asksCodeAgain: true), Fixed.addSheet(name: "2", phase: .running)))),
            RenderState(number: 15, slug: "login-claude-code-sent", content: .screen(.login(Fixed.loginScreen(.claude, waitsForAnswer: true), Fixed.addSheet(name: "2", phase: .running)))),
            RenderState(number: 15, slug: "login-claude-code-not-one-line", content: .screen(.login(Fixed.loginScreen(.claude, refusal: LoginScreen.codeNotOneLine), Fixed.addSheet(name: "2", phase: .running)))),
            RenderState(number: 15, slug: "login-codex", content: .screen(.login(Fixed.loginScreen(.codex), Fixed.addSheet(.codex, name: "2", phase: .running)))),
            RenderState(number: 15, slug: "login-codex-device-before-code", content: .screen(.login(Fixed.deviceCodeScreen(link: nil, code: nil), Fixed.addSheet(.codex, name: "2", phase: .running)))),
            RenderState(number: 15, slug: "login-codex-device", content: .screen(.login(Fixed.deviceCodeScreen(), Fixed.addSheet(.codex, name: "2", phase: .running)))),
            RenderState(number: 15, slug: "login-codex-device-refused", content: .screen(.login(Fixed.deviceCodeScreen(link: nil, code: nil, refused: true), Fixed.addSheet(.codex, name: "2", phase: .failed(LoginScreen.deviceCodeUnavailable))))),
            RenderState(number: 15, slug: "login-codex-device-timed-out", content: .screen(.login(Fixed.deviceCodeScreen(), Fixed.addSheet(.codex, name: "2", phase: .failed(CLILogin.timedOut))))),
            RenderState(number: 15, slug: "login-failed", content: .screen(.login(Fixed.loginScreen(.claude), Fixed.addSheet(name: "2", phase: .failed("로그인하지 못했어요 (종료 코드 1)"))))),
            RenderState(number: 15, slug: "relogin-before-start", content: .screen(.login(
                LoginScreen(provider: .codex, title: Fixed.four()[3].name + " 다시 로그인"),
                AddAccountScreens.relogin(Fixed.four()[3], homeDirectory: "/fixed", commandFound: true)
            ))),
            RenderState(number: 15, slug: "relogin-link", content: .screen(.login(reloginScreen(asksCodeAgain: false), reloginRunning))),
            RenderState(number: 15, slug: "relogin-code-again", content: .screen(.login(reloginScreen(asksCodeAgain: true), reloginRunning))),
            RenderState(number: 16, slug: "reset-credits-codex", content: .panel(Fixed.snapshot(Fixed.credits()), popover: "/fixed/.codex")),
            RenderState(number: 16, slug: "reset-credits-claude", content: .panel(Fixed.snapshot(Fixed.credits()), popover: "/fixed/.claude")),
            RenderState(number: 16, slug: "reset-credits-loading", content: .panel(Fixed.snapshot(Fixed.credits(codex: .loading)), popover: "/fixed/.codex")),
            RenderState(number: 16, slug: "reset-credits-failed", content: .panel(Fixed.snapshot(Fixed.credits(codex: .failed)), popover: "/fixed/.codex")),
            RenderState(number: 16, slug: "reset-credits-stages", content: .panel(Fixed.snapshot(Fixed.stagedCredits()), popover: "/fixed/.codex")),
            RenderState(number: 16, slug: "reset-credits-stages-rereading", content: .panel(Fixed.snapshot(Fixed.stagedCredits(rereading: true)), popover: "/fixed/.codex")),
            RenderState(number: 16, slug: "reset-credits-chip-stages", content: .panel(Fixed.snapshot(Fixed.chipStages()))),
            RenderState(number: 16, slug: "reset-credits-chip-unknown", content: .panel(Fixed.snapshot(Fixed.chipsWithoutStage()))),
            RenderState(number: 17, slug: "mac-totals", content: .panel(Fixed.macTotals())),
            RenderState(number: 17, slug: "mac-totals-denied", content: .panel(Fixed.macTotals(MacTotalsState(status: .accessDenied)))),
            RenderState(number: 17, slug: "settings-mac-totals-confirm", content: .screen(.settings(Fixed.settings(), confirmingMacTotals: true))),
            RenderState(number: 17, slug: "settings-mac-totals-on", content: .screen(.settings(Fixed.settings(macTotals: Fixed.macTotalsState)))),
            RenderState(number: 17, slug: "settings-mac-totals-denied", content: .screen(.settings(Fixed.settings(macTotals: MacTotalsState(status: .accessDenied))))),
            RenderState(number: 18, slug: "settings-login-sync-none", content: .screen(.settings(Fixed.loginSyncSettings(standing: .alone)))),
            RenderState(number: 18, slug: "settings-login-sync-offer", content: .screen(.settings(Fixed.loginSyncSettings(peers: [LoginSyncPeer(name: "MacBook Air")])))),
            RenderState(number: 18, slug: "settings-login-sync-offer-several", content: .screen(.settings(Fixed.loginSyncSettings(
                standing: .shared(macs: ["MacBook Air", "Mac mini"], behind: 0), peers: [LoginSyncPeer(name: "MacBook Air"), LoginSyncPeer(name: "Mac mini")])))),
            RenderState(number: 18, slug: "settings-login-sync-on", content: .screen(.settings(Fixed.loginSyncSettings(pressed: true, consentOn: true, peers: [LoginSyncPeer(name: "MacBook Air")])))),
            RenderState(number: 18, slug: "settings-login-sync-on-outdated", content: .screen(.settings(Fixed.loginSyncSettings(
                pressed: true, consentOn: true, peers: [LoginSyncPeer(name: "MacBook Air"), LoginSyncPeer(name: "Mac mini", knowsChain: false)])))),
            RenderState(number: 18, slug: "settings-login-sync-on-cannot-reach", content: .screen(.settings(Fixed.loginSyncSettings(
                standing: .shared(macs: ["MacBook Air"], behind: 1), pressed: true, consentOn: true, peers: [LoginSyncPeer(name: "MacBook Air")], cannotReach: ["MacBook Air"])))),
            RenderState(number: 18, slug: "settings-login-sync-receiving", content: .screen(.settings(Fixed.loginSyncSettings(
                consentOn: true, peers: [LoginSyncPeer(name: "MacBook Air")], pressedOn: ["MacBook Air"])))),
            RenderState(number: 18, slug: "account-login-sync-shared-off", content: .screen(.account(Fixed.loginSyncAccount(standing: .shared(macs: ["MacBook Air"], behind: 0))))),
            RenderState(number: 18, slug: "account-login-sync-receiving", content: .screen(.account(Fixed.loginSyncAccount(
                standing: .shared(macs: ["MacBook Air"], behind: 0), consentOn: true, pressedOn: ["MacBook Air"])))),
            RenderState(number: 18, slug: "account-login-sync-on", content: .screen(.account(Fixed.loginSyncAccount(standing: .shared(macs: ["MacBook Air"], behind: 1), pressed: true, consentOn: true)))),
            RenderState(number: 18, slug: "account-login-sync-cannot-reach", content: .screen(.account(Fixed.loginSyncAccount(
                standing: .shared(macs: ["MacBook Air"], behind: 1), pressed: true, consentOn: true, cannotReach: ["MacBook Air"])))),
            RenderState(number: 18, slug: "account-login-sync-split", content: .screen(.account(Fixed.loginSyncAccount(standing: .split, pressed: true, consentOn: true)))),
            RenderState(number: 18, slug: "account-login-sync-rewound", content: .screen(.account(Fixed.loginSyncAccount(standing: .rewound, pressed: true, consentOn: true)))),
            RenderState(number: 18, slug: "account-login-sync-behind-off", content: .screen(.account(Fixed.loginSyncAccount(standing: .behind(macID: "0123456789abcdef", macName: "MacBook Air"))))),
            RenderState(number: 19, slug: "update-available", content: .panel(Fixed.snapshot(Fixed.four()), updates: UpdateStatus(notice: Fixed.release()))),
            RenderState(number: 19, slug: "update-page-only", content: .panel(Fixed.snapshot(Fixed.four()), updates: UpdateStatus(notice: Fixed.release(signed: false)))),
            RenderState(number: 19, slug: "update-downloading", content: .panel(Fixed.snapshot(Fixed.four()), updates: UpdateStatus(
                notice: Fixed.release(), progress: UpdateProgress(version: Fixed.release().version, stage: .downloading)))),
            RenderState(number: 19, slug: "update-busy-login", content: .panel(Fixed.snapshot(Fixed.four()), updates: UpdateStatus(notice: Fixed.release(), problem: .busy(.login)))),
            RenderState(number: 19, slug: "update-signature-failed", content: .panel(Fixed.snapshot(Fixed.four()), updates: UpdateStatus(
                notice: Fixed.release(), problem: .stopped(.verify(.signatureInvalid))))),
            RenderState(number: 19, slug: "update-not-installed", content: .panel(Fixed.snapshot(Fixed.four()), updates: UpdateStatus(problem: .notInstalled(Fixed.release().version)))),
            RenderState(number: 19, slug: "update-long-version-translocated", content: .panel(Fixed.snapshot(Fixed.four()), updates: UpdateStatus(
                notice: Fixed.release(tag: "v10.12.100"), problem: .stopped(.place(.translocated))))),
            RenderState(number: 19, slug: "settings-update-available", content: .screen(.settings(Fixed.settings(updates: UpdateStatus(
                notice: Fixed.release(), byHand: .newer(Fixed.release().version)))))),
            RenderState(number: 19, slug: "settings-update-downloading", content: .screen(.settings(Fixed.settings(updates: UpdateStatus(
                notice: Fixed.release(), progress: UpdateProgress(version: Fixed.release().version, stage: .downloading)))))),
            RenderState(number: 19, slug: "settings-update-signature-failed", content: .screen(.settings(Fixed.settings(updates: UpdateStatus(
                notice: Fixed.release(), problem: .stopped(.verify(.signatureInvalid))))))),
            RenderState(number: 19, slug: "settings-update-long-version-translocated", content: .screen(.settings(Fixed.settings(updates: UpdateStatus(
                notice: Fixed.release(tag: "v10.12.100"), problem: .stopped(.place(.translocated))))))),
            RenderState(number: 19, slug: "settings-update-checked-held-back", content: .screen(.settings(Fixed.settings(updates: UpdateStatus(byHand: .heldBack))))),
        ]
    }()
}

extension Fixed {
    /// A release on this repository's page; `signed` false leaves out the
    /// signature file, so only the release page is offered.
    static func release(tag: String = "v1.3.0", signed: Bool = true) -> LatestRelease {
        let base = "https://github.com/ukkiee/ai-usage-bar/releases/download/\(tag)/"
        let digest = "sha256:" + String(repeating: "ab", count: 32)
        var assets = [ReleaseAsset(name: UpdatePackage.diskImageName(tag: tag), size: 9_000_000, digest: digest, url: base + UpdatePackage.diskImageName(tag: tag))]
        if signed {
            assets.append(ReleaseAsset(name: UpdatePackage.signatureName(tag: tag), size: 89, digest: digest, url: base + UpdatePackage.signatureName(tag: tag)))
        }
        return LatestRelease(version: ReleaseVersion(tag: tag)!, tag: tag, page: URL(string: "https://github.com/ukkiee/ai-usage-bar/releases/tag/\(tag)")!,
                             package: try? UpdatePackage.select(assets, tag: tag).get())
    }

    /// A Codex login screen running `codex login --device-auth`.
    static func deviceCodeScreen(link: String? = "https://auth.openai.com/codex/device", code: String? = "ABCD-EFGH", refused: Bool = false) -> LoginScreen {
        var screen = LoginScreen(provider: .codex)
        screen.begin(method: .deviceCode)
        screen.progress = LoginProgress(link: link, deviceCode: code, deviceCodeRefused: refused)
        return screen
    }

    /// A login screen whose CLI printed its link.
    static func loginScreen(_ provider: Provider, code: String = "", asksCodeAgain: Bool = false, waitsForAnswer: Bool = false, refusal: String? = nil) -> LoginScreen {
        var screen = LoginScreen(provider: provider)
        screen.progress = LoginProgress(link: "https://claude.ai/oauth/authorize?code=true", asksCodeAgain: asksCodeAgain, waitsForAnswer: waitsForAnswer)
        screen.code = code
        screen.codeRefusal = refusal
        return screen
    }

    /// The new-account form with example values: Claude, "work",
    /// links shared like claude-sub.
    static func addSheet(_ provider: Provider = .claude, name: String = "work", problem: String? = nil, phase: AddAccountSheet.Phase = .editing) -> AddAccountSheet {
        AddAccountSheet(
            provider: provider, name: name, folderText: "폴더: ~/." + provider.rawValue + "-" + name,
            hint: provider == .claude
                ? "설정·스킬·플러그인은 claude-sub처럼 기본 계정과 공유해요. 사용자 MCP는 따로 등록해야 해요."
                : "설정·스킬·플러그인은 codex-work처럼 기본 계정과 공유해요.",
            problem: problem, canLogIn: problem == nil, phase: phase
        )
    }

    /// The settings screens over the four example Accounts plus a backup
    /// copy of codex (hidden, badge "W" like codex-work), with codex-work's
    /// login expired: the copy warning, the expired status, a hidden row and
    /// a shared badge in one list.
    /// `addedByHand`: the backup copy was added with "Add Existing Folder…".
    /// `fableOff`: claude's Fable switch is off.
    /// The third row lifted by the middle of its handle and dragged into the
    /// upper half of the second: its card hangs between the first two rows,
    /// and the row that was second has stepped down out of its gap.
    static func dragThirdRowToSecond(_ model: SettingsModel) -> AccountDrag {
        let ids = model.accounts.map(\.id)
        let layout = AccountDrag.Layout(rowHeight: 40, spacing: 2)
        var drag = AccountDrag(ids: ids, dragging: ids[2], liftedAt: 2 * 42 + 20, layout: layout)!
        drag.move(to: 42 + 12, onList: true, layout: layout)
        return drag
    }

    /// The same drag, lifted before a refresh listed the last row: the list
    /// draws it over the rows as listed now, with the card and its gap where
    /// they would be had the last row been there all along.
    static func dragThirdRowToSecondBeforeLastWasFound(_ model: SettingsModel) -> AccountDrag {
        let ids = Array(model.accounts.map(\.id).dropLast())
        let layout = AccountDrag.Layout(rowHeight: 40, spacing: 2)
        var drag = AccountDrag(ids: ids, dragging: ids[2], liftedAt: 2 * 42 + 20, layout: layout)!
        drag.move(to: 42 + 12, onList: true, layout: layout)
        return drag
    }

    /// The "Remove Account" confirmation of a settings row, as `AccountRemoval`
    /// words it; `lock` stands for a folder that may not go to the Trash.
    static func removal(_ row: SettingsAccountRow, lock: String? = nil) -> RemovalConfirmation {
        RemovalConfirmation(accountID: row.id, title: RemovalConfirmation.title(row.name), isCopy: row.copyWarning != nil, trashLock: lock)
    }

    /// Mac Totals on, with two Other Macs read and one not downloaded. Its
    /// "claude" is this Mac's "claude"; "claude-team" is on that Mac only.
    static let macTotalsState: MacTotalsState = {
        let claude = String(repeating: "a", count: 64), team = String(repeating: "b", count: 64)
        let today = LedgerDay(now, timeZone: timeZone)
        func rows(_ scale: Int) -> [MacLedgerRow] {
            (0..<30).map { offset in
                let tokens = scale * (20 + (offset * 7) % 13)
                return MacLedgerRow(day: today.adding(days: -offset), model: "claude-opus-5-5",
                                    counts: TokenCounts(input: tokens * 10, output: tokens * 3, cacheRead: tokens * 80, cacheWrite5m: 0, cacheWrite1h: 0, tokenUsage: tokens * 93))
            }
        }
        let air = MacLedger(macID: "0123456789abcdef", macName: "MacBook Air", writtenAt: minutes(-4), timeZone: timeZone.identifier, accounts: [
            MacLedgerAccount(loginIdentity: claude, provider: .claude, name: "claude", isHidden: false, rows: rows(1_000)),
            MacLedgerAccount(loginIdentity: team, provider: .claude, name: "claude-team", isHidden: false, rows: rows(600)),
        ], kind: .laptop, appVersion: "0.3.0")
        let mini = MacLedger(macID: "0011223344556677", macName: "Mac mini", writtenAt: minutes(-180), timeZone: timeZone.identifier, accounts: [], kind: .desktop)
        return MacTotalsState(
            status: .ready,
            others: [OtherMac(id: air.macID, ledger: air), OtherMac(id: mini.macID, ledger: mini), OtherMac(id: "fedcba9876543210", problem: .notDownloaded)],
            thisMac: MacTotalsMac(id: "1111222233334444", name: "MacBook Pro", kind: .laptop, appVersion: "0.3.0")
        )
    }()

    static func macTotals(_ state: MacTotalsState = macTotalsState) -> Snapshot {
        var accounts = four()
        accounts[0].loginIdentity = String(repeating: "a", count: 64)
        var snapshot = snapshot(accounts)
        snapshot.macTotals = state
        return snapshot
    }

    static func settings(display: PanelDisplay = PanelDisplay(), addedByHand: Bool = false, fableOff: Bool = false, macTotals: MacTotalsState? = nil,
                         loginSync: LoginSyncState? = nil, standing: LoginSyncStanding? = nil, syncOn: Bool = false,
                         updates: UpdateStatus = UpdateStatus()) -> SettingsModel {
        var accounts = four()
        accounts[2].isCopy = true
        accounts[3].problem = .loginExpired
        var backup = account(.codex, "codex-backup", badge: "W", email: "me@example.com", plan: "Pro 100", [])
        backup.isCopy = true
        backup.isHidden = true
        accounts.append(backup)
        for index in accounts.indices where accounts[index].provider == .codex && !accounts[index].isCopy {
            accounts[index].loginSync = standing
            accounts[index].loginIdentity = Fixed.codexIdentity
            accounts[index].accessExpiresAt = Fixed.now.addingTimeInterval(3 * 86_400)
        }
        var snapshot = snapshot(accounts)
        snapshot.macTotals = macTotals
        snapshot.loginSync = loginSync
        var settings = AppSettings(display: display, macTotals: macTotals != nil, codexLoginSync: syncOn)
        settings.accounts[backup.id] = AccountSettings(badge: "W", isHidden: true)
        if addedByHand { settings.addFolder(backup.id) }
        if fableOff { settings.setModelLimit(UsageWindow.modelScopedID("Fable"), on: false, for: accounts[0].id) }
        return SettingsModel(snapshot: snapshot, settings: settings, launchAtLogin: true, version: "0.1.0", homeDirectory: "/fixed", now: Fixed.now, updates: updates,
                             timeZone: Fixed.timeZone)
    }

    /// The Login Identity of the Codex logins in `settings`.
    static let codexIdentity = String(repeating: "c", count: 64)

    /// The settings screen with "iCloud Sync" on and the Codex logins standing
    /// as `standing` says; `pressed`: "Sync" pressed on this Mac, `consentOn`:
    /// Sync on, here or from `pressedOn`.
    static func loginSyncSettings(standing: LoginSyncStanding = .shared(macs: ["MacBook Air"], behind: 0), pressed: Bool = false, consentOn: Bool = false,
                                  peers: [LoginSyncPeer] = [], pressedOn: [String] = [], cannotReach: [String] = []) -> SettingsModel {
        var state = LoginSyncState(status: .ready, consents: consentOn ? [Fixed.codexIdentity: LoginSyncConsentMark(on: true, at: Fixed.now)] : [:], peers: peers,
                                   pressedOn: pressedOn)
        // The Macs out of reach are on the first Codex login with a Login Sync section only.
        if !cannotReach.isEmpty, let first = settings(macTotals: macTotalsState, loginSync: state, standing: standing, syncOn: pressed).accounts.first(where: { $0.loginSync != nil }) {
            state.logins[first.id] = LoginSyncLogin(peers: peers, cannotReach: cannotReach)
        }
        return settings(macTotals: macTotalsState, loginSync: state, standing: standing, syncOn: pressed)
    }

    /// The first Codex Account's screen with Login Sync at work.
    static func loginSyncAccount(standing: LoginSyncStanding, pressed: Bool = false, consentOn: Bool = false, pressedOn: [String] = [],
                                 cannotReach: [String] = []) -> SettingsAccountRow {
        loginSyncSettings(standing: standing, pressed: pressed, consentOn: consentOn, peers: [LoginSyncPeer(name: "MacBook Air")], pressedOn: pressedOn,
                          cannotReach: cannotReach)
            .accounts.first { $0.loginSync != nil }!
    }
}

extension Fixed {
    /// How far a Reset Credit list has been read. The app never claims, so
    /// there is no claim state to draw.
    enum CreditList {
        case read, loading, failed
    }

    /// The four example Accounts with Reset Credits: claude holds a weekly
    /// grant and a Fable grant of two resets (one not usable now), codex two
    /// credits (one never expires), codex-work none. `codexWork` gives
    /// codex-work one credit in that state instead.
    static func credits(codex: CreditList = .read, codexWork: CreditList? = nil, claude: CreditList = .read) -> [AccountSnapshot] {
        var accounts = four()
        let grants = [
            ResetCreditItem(id: "grant_weekly", kind: .weekly, expiresAt: seoul("2026-12-16 13:59"), clears: ["seven_day"]),
            ResetCreditItem(id: "grant_fable", kind: .fable, count: 2, expiresAt: seoul("2026-12-20 09:00"), isUsable: false, clears: ["seven_day_overage_included"]),
        ]
        accounts[0].resetCredits = 3
        accounts[0].resetCreditList = list(claude, items: grants)
        accounts[2].resetCreditList = list(codex, items: [
            ResetCreditItem(id: "credit_a", kind: .full, expiresAt: seoul("2026-12-11 07:00")),
            ResetCreditItem(id: "credit_b", kind: .full, expiresAt: nil),
        ])
        if let codexWork {
            accounts[3].resetCredits = 1
            accounts[3].resetCreditList = list(codexWork, items: [ResetCreditItem(id: "credit_w", kind: .full, expiresAt: nil)])
        }
        return accounts
    }

    /// codex holding one credit in each expiry stage as `now` sees them:
    /// 36 hours left (red), 4 days (orange), 9 days (yellow), never (green).
    /// `rereading`: the list is being read again over those rows.
    static func stagedCredits(rereading: Bool = false) -> [AccountSnapshot] {
        var accounts = four()
        accounts[2].resetCredits = 4
        accounts[2].resetCreditList = list(.read, items: [
            ResetCreditItem(id: "credit_red", kind: .full, expiresAt: seoul("2026-12-02 21:00")),
            ResetCreditItem(id: "credit_orange", kind: .full, expiresAt: seoul("2026-12-05 09:00")),
            ResetCreditItem(id: "credit_yellow", kind: .full, expiresAt: seoul("2026-12-10 09:00")),
            ResetCreditItem(id: "credit_green", kind: .full, expiresAt: nil),
        ])
        accounts[2].resetCreditList.isLoading = rereading
        return accounts
    }

    private static func list(_ state: CreditList, items: [ResetCreditItem]) -> ResetCreditList {
        var list = ResetCreditList(items: items)
        switch state {
        case .read: break
        case .loading: list.items = nil; list.isLoading = true
        case .failed: list.items = nil; list.loadFailed = true
        }
        return list
    }
}

extension Fixed {
    /// One chip in each step as `now` sees its earliest credit: claude's
    /// weekly grant 36 hours out beside a Fable grant 3 months out (red),
    /// claude-sub's grant 4 days out (orange), codex's credit 10 days out
    /// beside one that never expires (yellow), codex-work's never (green).
    static func chipStages() -> [AccountSnapshot] {
        var accounts = four()
        accounts[0].resetCreditList = ResetCreditList(items: [
            ResetCreditItem(id: "grant_weekly", kind: .weekly, expiresAt: seoul("2026-12-02 21:00"), clears: ["seven_day"]),
            ResetCreditItem(id: "grant_fable", kind: .fable, expiresAt: seoul("2027-03-01 09:00"), clears: ["seven_day_overage_included"]),
        ])
        accounts[1].resetCreditList = ResetCreditList(items: [
            ResetCreditItem(id: "grant_session", kind: .session, expiresAt: seoul("2026-12-05 09:00"), clears: ["five_hour"]),
        ])
        accounts[2].resetCredits = 2
        accounts[2].resetCreditList = ResetCreditList(items: [
            ResetCreditItem(id: "credit_soon", kind: .full, expiresAt: seoul("2026-12-11 09:00")),
            ResetCreditItem(id: "credit_never", kind: .full, expiresAt: nil),
        ])
        accounts[3].resetCredits = 1
        accounts[3].resetCreditList = ResetCreditList(items: [ResetCreditItem(id: "credit_w", kind: .full, expiresAt: nil)])
        return accounts
    }

    /// Chips with no step, in the default text colour: codex counts two
    /// before its list is read, codex-work counts one with an empty list,
    /// and claude has none left ("None", dimmed).
    static func chipsWithoutStage() -> [AccountSnapshot] {
        var accounts = four()
        accounts[0].resetCreditList = ResetCreditList(items: [])
        accounts[2].resetCredits = 2
        accounts[2].resetCreditList = ResetCreditList()
        accounts[3].resetCredits = 1
        accounts[3].resetCreditList = ResetCreditList(items: [])
        return accounts
    }
}
