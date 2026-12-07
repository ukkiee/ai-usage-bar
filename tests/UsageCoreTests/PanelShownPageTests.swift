import CoreGraphics
import Testing
@testable import UsageCore

/// The leaving screen slides out as the very page and height the window had
/// as the slide began, or as a watched change asking for the move was about
/// to land, whatever its screen would make now (spec 4.15 패널 화면 전환,
/// AC-14).
/// `Panel` steps through what `PanelController` does on a move: the move's
/// own fit, layouts before the slide's frame, the frame, the end.
/// Not covered here: that `PanelController` fits every frame through
/// `PanelShownPage`; this target has no AppKit.
@Suite struct PanelShownPageTests {
    typealias Page = (title: String, height: CGFloat)

    struct Panel {
        var screen: PanelScreen
        /// What each screen's page is made from now: the flow, the snapshot,
        /// the settings the controller reads.
        var made: [PanelScreen: Page]
        var hold = PanelSlideHold()
        var pages = PanelShownPage<String>()
        /// The screens whose pages were made, in order.
        var makes: [PanelScreen] = []
        /// Screens whose subject is gone (an Account off the list, a login
        /// closed): their page is a stand-in that does not stand.
        var gone: Set<PanelScreen> = []

        init(_ screen: PanelScreen, _ made: [PanelScreen: Page]) {
            self.screen = screen
            self.made = made
            fit()
        }

        @discardableResult mutating func fit() -> PanelShownPage<String>.Shown {
            let made = made
            let gone = gone
            var makes: [PanelScreen] = []
            let shown = pages.next(screen, hold: hold) { screen in
                makes.append(screen)
                // A screen with nothing behind it falls back as the controller does.
                let page = made[screen] ?? made[.settings] ?? ("", 0)
                return (page.title, page.height, made[screen] != nil && !gone.contains(screen))
            }
            self.makes += makes
            return shown
        }

        /// The move and its own fit, which draws the leaving screen once more.
        /// `byChange`: a watched change took the screen away (the observation's
        /// follow, a login closed); otherwise the user asked for the move.
        mutating func navigate(to next: PanelScreen, byChange: Bool = false) -> (slide: Int, leaving: PanelShownPage<String>.Shown) {
            let height = pages.last?.height ?? 0
            let leaving = hold.drawn(screen)
            pages.begin(hold: hold, byChange: byChange)
            screen = next
            let slide = hold.begin(leaving: leaving, height: height)
            return (slide, fit())
        }

        /// The slide's frame on the window: the next screen, made now.
        mutating func frame(_ slide: Int) -> PanelShownPage<String>.Shown? {
            guard hold.slides(slide) else { return nil }
            let shown = fit()
            _ = hold.framed(slide, at: 0)
            return shown
        }
    }

    static let usage: Page = ("사용량", 492)
    static let codexLogin: Page = ("Codex에 다시 로그인", 257)
    /// What the login screen makes once the flow is emptied.
    static let emptied: Page = ("Claude에 로그인", 279)

    /// "다시 로그인" asked for while the snapshot changes under the panel:
    /// the layouts before the slide's frame keep the usage page at 492pt.
    @Test func enteringReloginKeepsTheUsagePageUntilItsFrame() throws {
        var panel = Panel(.usage, [.usage: Self.usage, .relogin("a"): Self.codexLogin])
        let move = panel.navigate(to: .relogin("a"))
        panel.made[.usage] = ("사용량 갱신됨", 540)
        let early = panel.fit()
        #expect(move.leaving.page == "사용량" && move.leaving.height == 492)
        #expect(early.page == "사용량" && early.height == 492)
        let next = panel.frame(move.slide)
        let framed = try #require(next)
        #expect(framed.screen == .relogin("a") && framed.page == "Codex에 다시 로그인" && framed.height == 257)
    }

    /// X on the Codex login, and a login that went through: the flow is
    /// emptied before the screen leaves, yet the leaving page stays the
    /// Codex login at 257pt, never a Claude form at 279pt.
    @Test(arguments: ["cancel", "success"])
    func leavingALoginKeepsItsPageAfterTheFlowEmpties(_ end: String) throws {
        var panel = Panel(.relogin("a"), [.usage: Self.usage, .relogin("a"): Self.codexLogin])
        panel.made[.relogin("a")] = Self.emptied
        if end == "success" { panel.made[.usage] = ("사용량, 새 로그인", 510) }
        let move = panel.navigate(to: .usage)
        let early = panel.fit()
        for shown in [move.leaving, early] {
            #expect(shown.screen == .relogin("a"))
            #expect(shown.page == "Codex에 다시 로그인" && shown.height == 257)
        }
        #expect(!panel.makes.dropFirst().contains(.relogin("a")))
        let next = panel.frame(move.slide)
        let framed = try #require(next)
        #expect(framed.screen == .usage && framed.page == (end == "success" ? "사용량, 새 로그인" : "사용량"))
    }

    /// The Account shown left the list: its page slides out as it was, not as
    /// the settings page its screen now falls back to.
    @Test func aGoneAccountsPageSlidesOutAsItWas() throws {
        var panel = Panel(.account("a"), [.settings: ("설정", 420), .account("a"): ("계정 a", 300)])
        panel.made[.account("a")] = nil
        let move = panel.navigate(to: .settings)
        let early = panel.fit()
        for shown in [move.leaving, early] {
            #expect(shown.screen == .account("a") && shown.page == "계정 a" && shown.height == 300)
        }
        let next = panel.frame(move.slide)
        let framed = try #require(next)
        #expect(framed.screen == .settings && framed.page == "설정" && framed.height == 420)
    }

    /// Back from an Account: the Account page leaves as drawn, and the
    /// settings page is made for the slide with what it shows now.
    @Test func backLeavesThePageDrawnAndMakesTheNextOne() throws {
        var panel = Panel(.account("a"), [.settings: ("설정", 420), .account("a"): ("계정 a", 300)])
        let move = panel.navigate(to: .settings)
        panel.made[.settings] = ("설정, 계정 하나 더", 462)
        #expect(move.leaving.page == "계정 a" && move.leaving.height == 300)
        let next = panel.frame(move.slide)
        let framed = try #require(next)
        #expect(framed.page == "설정, 계정 하나 더" && framed.height == 462)
        let again = panel.fit()
        #expect(again.page == "설정, 계정 하나 더")
    }

    /// A second move before the first's frame: the page on the window, the
    /// usage page, is the one that leaves, and only the last screen is made.
    @Test func aSecondMoveBeforeTheFirstFrameKeepsThePageOnTheWindow() throws {
        var panel = Panel(.usage, [.usage: Self.usage, .settings: ("설정", 420), .account("a"): ("계정 a", 300)])
        let first = panel.navigate(to: .settings)
        panel.made[.usage] = ("사용량 갱신됨", 540)
        let second = panel.navigate(to: .account("a"))
        #expect(second.leaving.screen == .usage && second.leaving.page == "사용량" && second.leaving.height == 492)
        let late = panel.frame(first.slide)
        #expect(late == nil)
        let next = panel.frame(second.slide)
        let framed = try #require(next)
        #expect(framed.screen == .account("a") && framed.page == "계정 a")
        #expect(panel.makes == [.usage, .account("a")])
    }

    /// An Account left the list: the page that makes its screen now reads a
    /// list without it (no "계정 제거", 210pt), and a fit between the change
    /// and its move already made that page. The leaving screen is still the
    /// page the window had as the change was about to land, 244pt, at every
    /// fit until the slide's frame; it is let go once the next page is on.
    @Test func aGoneAccountSlidesOutAsThePageBeforeTheChange() throws {
        var panel = Panel(.account("a"), [.settings: ("설정", 420), .account("a"): ("계정 a, 제거 버튼", 244)])
        panel.pages.changeComing()
        panel.made[.account("a")] = ("계정 a, 버튼 없음", 210)
        panel.gone.insert(.account("a"))
        #expect(panel.fit().page == "계정 a, 버튼 없음")
        let move = panel.navigate(to: .settings, byChange: true)
        panel.pages.changeLanded()
        let early = panel.fit()
        for shown in [move.leaving, early] {
            #expect(shown.screen == .account("a") && shown.page == "계정 a, 제거 버튼" && shown.height == 244)
        }
        let next = panel.frame(move.slide)
        let framed = try #require(next)
        #expect(framed.screen == .settings && framed.page == "설정")
        #expect(panel.pages.leaving == nil)
    }

    /// A second move before the first's frame: the window still shows the
    /// page the first move holds, so that one leaves, not the one made again
    /// after the change.
    @Test func aSecondMoveKeepsThePageTheFirstHolds() throws {
        var panel = Panel(.account("a"), [.settings: ("설정", 420), .account("a"): ("계정 a, 제거 버튼", 244), .usage: Self.usage])
        panel.pages.changeComing()
        panel.made[.account("a")] = ("계정 a, 버튼 없음", 210)
        panel.gone.insert(.account("a"))
        panel.fit()
        let first = panel.navigate(to: .settings, byChange: true)
        panel.pages.changeLanded()
        let second = panel.navigate(to: .usage)
        #expect(second.leaving.page == "계정 a, 제거 버튼" && second.leaving.height == 244)
        #expect(panel.frame(first.slide) == nil)
        #expect(panel.fit().page == "계정 a, 제거 버튼")
        let next = panel.frame(second.slide)
        let framed = try #require(next)
        #expect(framed.page == "사용량" && panel.pages.leaving == nil)
    }

    /// A watched change that moved nothing is redrawn on the window; a later
    /// move leaves from that page, not from the one before the change.
    @Test func aChangeThatMovesNothingLeavesFromThePageRedrawn() {
        var panel = Panel(.settings, [.settings: ("설정", 420), .account("a"): ("계정 a", 300)])
        panel.pages.changeComing()
        panel.made[.settings] = ("설정, 계정 하나 더", 462)
        panel.fit()
        panel.pages.changeLanded()
        let move = panel.navigate(to: .account("a"))
        #expect(move.leaving.page == "설정, 계정 하나 더" && move.leaving.height == 462)
    }

    /// A refresh drawn on the window (an Account's block in, 72pt to 258pt)
    /// before the observation's own step ran, then the gear: the usage page
    /// leaves as the window drew it last, not as it was before the refresh.
    @Test func aMoveAskedForAfterARedrawLeavesFromThePageDrawn() throws {
        var pages = PanelShownPage<String>()
        var hold = PanelSlideHold()
        _ = pages.next(.usage, hold: hold) { _ in ("사용량, 계정 없음", 72, true) }
        pages.changeComing()
        let drawn = pages.next(.usage, hold: hold) { _ in ("사용량, 계정 하나", 258, true) }
        pages.begin(hold: hold)
        let slide = hold.begin(leaving: .usage, height: drawn.height)
        let leaving = pages.next(.settings, hold: hold) { _ in ("설정", 420, true) }
        #expect(leaving.screen == .usage && leaving.page == "사용량, 계정 하나" && leaving.height == 258)
        #expect(hold.windowHeight(content: leaving.height) == 258)
        let slides = hold.slides(slide)
        #expect(slides)
        #expect(pages.next(.settings, hold: hold) { _ in ("설정", 420, true) }.page == "설정")
    }

    /// The same redraw between a change and its move, the user's move and
    /// one the change asks for side by side. A login emptied first (X, a
    /// login done) redraws its screen as a blank Claude form; the move that
    /// change asks for still slides the Codex login out. The gear asked for
    /// at that point slides out the blank form, which is what the window
    /// shows.
    @Test(arguments: [false, true])
    func onlyAMoveAChangeAsksForLeavesFromBeforeTheChange(byChange: Bool) {
        var panel = Panel(.relogin("a"), [.usage: Self.usage, .settings: ("설정", 420), .relogin("a"): Self.codexLogin])
        panel.pages.changeComing()
        panel.made[.relogin("a")] = Self.emptied
        panel.gone.insert(.relogin("a"))
        #expect(panel.fit().page == Self.emptied.title)
        let move = panel.navigate(to: byChange ? .usage : .settings, byChange: byChange)
        panel.pages.changeLanded()
        let early = panel.fit()
        let expected = byChange ? Self.codexLogin : Self.emptied
        for shown in [move.leaving, early] {
            #expect(shown.screen == .relogin("a") && shown.page == expected.title && shown.height == expected.height)
        }
    }

    /// Two watched changes before the observation acts on the first: the
    /// first only redraws the screen (an Account's three model rows in,
    /// 274pt to 416pt; a login waiting for its browser), and the second,
    /// arriving unobserved, takes the screen away. The page that leaves is
    /// the redrawn one, the last the window drew while the screen stood, not
    /// the one from before the first change nor the stand-in made after the
    /// second.
    @Test(arguments: ["account", "login"])
    func aGoneScreenLeavesAsItsLastStandingRedraw(_ kind: String) throws {
        let screen: PanelScreen = kind == "account" ? .account("a") : .relogin("a")
        let before: Page = kind == "account" ? ("계정 a", 274) : ("로그인 시작 버튼", 244)
        let redrawn: Page = kind == "account" ? ("계정 a, 모델 세 줄", 416) : ("로그인 대기 표시", 236)
        var panel = Panel(screen, [.usage: Self.usage, .settings: ("설정", 420), screen: before])
        panel.pages.changeComing()
        panel.made[screen] = redrawn
        #expect(panel.fit().page == redrawn.title)
        panel.made[screen] = kind == "account" ? nil : Self.emptied
        panel.gone.insert(screen)
        panel.fit()
        let move = panel.navigate(to: kind == "account" ? .settings : .usage, byChange: true)
        panel.pages.changeLanded()
        let early = panel.fit()
        for shown in [move.leaving, early] {
            #expect(shown.screen == screen && shown.page == redrawn.title && shown.height == redrawn.height)
        }
    }

    /// Opening again drops the hold: the screen is made afresh, not kept.
    @Test func reopeningMakesThePageAfresh() {
        var panel = Panel(.relogin("a"), [.usage: Self.usage, .relogin("a"): Self.codexLogin])
        _ = panel.navigate(to: .usage)
        panel.hold.cancel()
        panel.made[.usage] = ("사용량 갱신됨", 540)
        let shown = panel.fit()
        #expect(shown.screen == .usage && shown.page == "사용량 갱신됨" && shown.height == 540)
        #expect(panel.pages.leaving == nil)
    }
}
