import CoreGraphics
import Testing
@testable import UsageCore

/// Where the open Usage Panel stays and how tall it is while screens slide
/// (spec 4.8 창, 4.15 패널 화면 전환, AC-14), and which clicks take an open
/// popover's chip (spec 4.15 칩 줄, AC-39).
/// Not covered here: that `PanelController` asks these for every frame;
/// this target has no AppKit.
@Suite struct PanelPlaceAndSlideTests {
    static let visible = CGRect(x: 0, y: 0, width: 1280, height: 876)
    static let item = CGRect(x: 900, y: 876, width: 48, height: 22)
    /// The same item with a title 20pt wider: a status item keeps its right edge.
    static let widerItem = CGRect(x: 880, y: 876, width: 68, height: 22)

    // MARK: The open panel stays where it opened

    @Test func anOpenPanelStaysPutWhenTheItemChangesWidth() throws {
        var placement = PanelPlacement()
        placement.reopen()
        let opened = try #require(placement.spot(width: 380) { (Self.item, Self.visible) })
        let first = opened.frame(width: 380, height: 300)
        #expect(first == CGRect(x: 734, y: 570, width: 380, height: 300))

        for item in [Self.widerItem, CGRect(x: 936, y: 876, width: 12, height: 22)] {
            let kept = try #require(placement.spot(width: 380) { (item, Self.visible) })
            #expect(kept.frame(width: 380, height: 300) == first)
            // Only the height follows the content, under the same top edge.
            #expect(kept.frame(width: 380, height: 450) == CGRect(x: 734, y: 420, width: 380, height: 450))
        }
    }

    @Test func reopeningHangsThePanelUnderTheItemWhereItIsNow() throws {
        var placement = PanelPlacement()
        placement.reopen()
        _ = placement.spot(width: 380) { (Self.item, Self.visible) }
        placement.reopen()
        let spot = try #require(placement.spot(width: 380) { (Self.widerItem, Self.visible) })
        #expect(spot.frame(width: 380, height: 300) == CGRect(x: 724, y: 570, width: 380, height: 300))
    }

    @Test func aPanelOpenedWhileTheItemIsNowhereTakesItsPlaceOnceItIsBack() throws {
        var placement = PanelPlacement()
        placement.reopen()
        let got1 = placement.spot(width: 380) { nil }
        #expect(got1 == nil)
        let spot = try #require(placement.spot(width: 380) { (Self.item, Self.visible) })
        #expect(spot.x == 734)
    }

    // MARK: The screen the panel opened on changes under it

    static let leftVisible = CGRect(x: 0, y: 0, width: 1400, height: 876)
    static let rightVisible = CGRect(x: 1400, y: 0, width: 1280, height: 876)

    /// Opened on the right screen, which then goes away: the system moves the
    /// item to the left screen's menu bar, and the panel hangs under it there,
    /// inside that screen; opening again takes the same place.
    @Test func aPanelWhoseScreenWentAwayHangsInsideTheScreenItIsOnNow() throws {
        var placement = PanelPlacement()
        placement.reopen()
        let opened = try #require(placement.spot(width: 380) { (CGRect(x: 2300, y: 876, width: 48, height: 22), Self.rightVisible) })
        #expect(opened.x == 2134)

        let moved = CGRect(x: 1000, y: 876, width: 48, height: 22)
        let now = try #require(placement.spot(width: 380) { (moved, Self.leftVisible) })
        #expect(now.frame(width: 380, height: 300) == CGRect(x: 834, y: 570, width: 380, height: 300))
        // Its title changing width there keeps it put again.
        let kept = try #require(placement.spot(width: 380) { (CGRect(x: 980, y: 876, width: 68, height: 22), Self.leftVisible) })
        #expect(kept == now)

        placement.reopen()
        let reopened = try #require(placement.spot(width: 380) { (moved, Self.leftVisible) })
        #expect(reopened == now)
    }

    /// The same screen at a lower resolution: the panel would reach past its
    /// right edge, so it hangs under the item where it is now.
    @Test func aVisibleFrameShrunkUnderThePanelPutsItBackInside() throws {
        var placement = PanelPlacement()
        placement.reopen()
        _ = placement.spot(width: 380) { (Self.item, Self.visible) }
        let smaller = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let spot = try #require(placement.spot(width: 380) { (CGRect(x: 700, y: 700, width: 48, height: 22), smaller) })
        #expect(spot.frame(width: 380, height: 2000) == CGRect(x: 534, y: 6, width: 380, height: 688))
    }

    /// The Dock shows at the bottom while the panel is open: the panel stays
    /// where it is, though the item moved, and its height stops above the Dock.
    @Test func aVisibleFrameChangedAroundThePanelKeepsItPutAndAboveTheDock() throws {
        var placement = PanelPlacement()
        placement.reopen()
        _ = placement.spot(width: 380) { (Self.item, Self.visible) }
        let withDock = CGRect(x: 0, y: 70, width: 1280, height: 806)
        let spot = try #require(placement.spot(width: 380) { (Self.widerItem, withDock) })
        #expect(spot.frame(width: 380, height: 300) == CGRect(x: 734, y: 570, width: 380, height: 300))
        #expect(spot.frame(width: 380, height: 2000) == CGRect(x: 734, y: 76, width: 380, height: 794))
    }

    /// The item's window reports the main screen, but the click was on the
    /// right screen's copy of the item: either end of that copy hangs the
    /// panel at the same place, centred under the copy.
    @Test(arguments: [CGFloat(3122), 3150, 3178])
    func aClickAnywhereOnAnotherScreensCopyOfTheItemHangsThePanelUnderThatCopy(x: CGFloat) {
        let main = (frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 0, width: 1440, height: 876))
        let right = (frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visible: CGRect(x: 1440, y: 0, width: 1920, height: 1056))
        let place = PanelPlacement.itemPlace(
            item: CGRect(x: 1200, y: 876, width: 60, height: 24), itemScreen: main,
            screens: [main, right], click: CGPoint(x: x, y: 1070)
        )
        #expect(place.item == CGRect(x: 3120, y: 1056, width: 60, height: 24))
        #expect(place.visible == right.visible)
        let spot = PanelPlacement.Spot(width: 380, item: place.item, visible: place.visible)
        #expect(spot.x == 2960)
        #expect(spot.top == 1050)
    }

    /// Measured on three displays (2026-12-08): the item's window had moved
    /// to the left screen's menu bar, 695pt from that screen's right edge, as
    /// that screen became active, while on the main screen it sat 1514pt from
    /// the right edge. The last click was on the main screen, so the panel
    /// hangs under the item where it was last seen there, grown to its width
    /// now with its right edge kept: x 762, where the window came back to.
    @Test func aCopyOnTheClickedScreenIsWhereTheItemWasLastSeenThere() {
        let main = (frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), visible: CGRect(x: 0, y: 83, width: 2560, height: 1326))
        let left = (frame: CGRect(x: -1692, y: -1568, width: 1692, height: 3008), visible: CGRect(x: -1692, y: -1568, width: 1692, height: 3008))
        var seen = PanelPlacement.ItemSightings()
        seen.saw(CGRect(x: 826, y: 1414, width: 220, height: 22), onScreen: main.frame)
        let place = PanelPlacement.itemPlace(
            item: CGRect(x: -979, y: 1414, width: 284, height: 22), itemScreen: left,
            screens: [main, left], click: CGPoint(x: 949, y: 1440), seen: seen
        )
        #expect(place.item == CGRect(x: 762, y: 1414, width: 284, height: 22))
        #expect(place.visible == main.visible)
        #expect(PanelPlacement.Spot(width: 380, item: place.item, visible: place.visible).x == 714)
    }

    /// Each screen keeps only its latest sighting, and a sighting on one
    /// screen says nothing of another.
    @Test func sightingsAreKeptPerScreenLatestFirst() {
        let main = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let left = CGRect(x: -1692, y: -1568, width: 1692, height: 3008)
        var seen = PanelPlacement.ItemSightings()
        seen.saw(CGRect(x: 826, y: 1414, width: 220, height: 22), onScreen: main)
        seen.saw(CGRect(x: -915, y: 1414, width: 220, height: 22), onScreen: left)
        seen.saw(CGRect(x: 762, y: 1414, width: 284, height: 22), onScreen: main)
        #expect(seen.lastSeen(onScreen: main) == CGRect(x: 762, y: 1414, width: 284, height: 22))
        #expect(seen.lastSeen(onScreen: left) == CGRect(x: -915, y: 1414, width: 220, height: 22))
        #expect(seen.lastSeen(onScreen: CGRect(x: 2560, y: 155, width: 2056, height: 1285)) == nil)
    }

    /// A click on the item's own screen, or with no click at all, keeps the
    /// item where its window has it, whatever was seen there before.
    @Test func theItemsOwnScreenKeepsTheItemAsItsWindowHasIt() {
        let main = (frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 0, width: 1440, height: 876))
        let item = CGRect(x: 1200, y: 876, width: 60, height: 24)
        var seen = PanelPlacement.ItemSightings()
        seen.saw(CGRect(x: 1000, y: 876, width: 60, height: 24), onScreen: main.frame)
        for click in [CGPoint(x: 1210, y: 890), nil] {
            let place = PanelPlacement.itemPlace(item: item, itemScreen: main, screens: [main], click: click, seen: seen)
            #expect(place.item == item)
            #expect(place.visible == main.visible)
        }
    }

    @Test func thePanelIsPushedInsideTheScreenAndCappedByItsHeight() {
        let spot = PanelPlacement.Spot(width: 380, item: CGRect(x: 1250, y: 876, width: 30, height: 22), visible: Self.visible)
        #expect(spot.frame(width: 380, height: 2000) == CGRect(x: 900, y: 6, width: 380, height: 864))
    }

    /// A second display whose visible frame is its whole frame, sitting
    /// 155pt higher at its bottom: the copy of the item hangs 26.5pt under the
    /// visible top, so a long panel stops 6pt above the visible bottom, not
    /// 20.5pt under it.
    static let mainScreen = (frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), visible: CGRect(x: 0, y: 0, width: 2560, height: 1415))
    static let secondScreen = (frame: CGRect(x: 2560, y: 155, width: 2056, height: 1285), visible: CGRect(x: 2560, y: 155, width: 2056, height: 1285))
    static let mainItem = CGRect(x: 1900, y: 1413.5, width: 64, height: 22)

    @Test func aLongPanelOnASecondScreenStaysAboveItsVisibleBottom() throws {
        let place = PanelPlacement.itemPlace(item: Self.mainItem, itemScreen: Self.mainScreen, screens: [Self.mainScreen, Self.secondScreen], click: CGPoint(x: 3980, y: 1422))
        var placement = PanelPlacement()
        placement.reopen()
        let spot = try #require(placement.spot(width: 380) { place })
        let frame = spot.frame(width: 380, height: 1600)
        #expect(frame.maxY == 1407.5)
        // 6pt above the visible bottom at 155.
        #expect(frame.minY == 161)
    }

    /// The Dock shows and hides again under an open panel: the cap comes back
    /// to the 864pt it opened with.
    @Test func theCapComesBackOnceTheDockHides() throws {
        var placement = PanelPlacement()
        placement.reopen()
        let withDock = CGRect(x: 0, y: 70, width: 1280, height: 806)
        let caps = try [Self.visible, withDock, Self.visible].map { visible in
            try #require(placement.spot(width: 380) { (Self.item, visible) }).maxHeight
        }
        #expect(caps == [864, 794, 864])
    }

    /// A click pushed to the very top of the second screen is on that
    /// screen's copy of the item, as a click just under it is.
    @Test(arguments: [CGFloat(1440), 1439])
    func aClickAtTheTopOfASecondScreenHangsThePanelThere(y: CGFloat) {
        let place = PanelPlacement.itemPlace(item: Self.mainItem, itemScreen: Self.mainScreen, screens: [Self.mainScreen, Self.secondScreen], click: CGPoint(x: 3980, y: y))
        #expect(place.visible == Self.secondScreen.visible)
        #expect(place.item == Self.mainItem.offsetBy(dx: 2056, dy: 0))
    }

    // MARK: The leaving screen's height holds for a whole slide

    /// Measuring the next screen took 180 ms: the leaving screen keeps its
    /// 525pt for 0.25 s from the moment the slide's frame is on the window,
    /// not from the moment the slide was asked for.
    @Test func aSlowMeasurementStillHoldsTheHeightForAWholeSlide() {
        var hold = PanelSlideHold()
        let slide = hold.begin(leaving: .usage, height: 525)
        let got2 = hold.end(slide, at: 0.25)
        #expect(got2 == false)
        let slideSlides = hold.slides(slide)
        #expect(slideSlides)
        let got3 = hold.framed(slide, at: 0.18)
        #expect(got3 == 0.25)
        let got4 = hold.end(slide, at: 0.26)
        #expect(got4 == false)
        #expect(hold.windowHeight(content: 72) == 525)
        let got5 = hold.end(slide, at: 0.43)
        #expect(got5)
        #expect(hold.windowHeight(content: 72) == 72)
    }

    /// The item went off its window (displays changing) and the next screen
    /// could not be measured: nothing slides, nothing stays held, and the
    /// next slide once it is back holds as usual.
    @Test func aFailedMeasurementHoldsNothingAndTheNextSlideHoldsAgain() {
        var hold = PanelSlideHold()
        let lost = hold.begin(leaving: .usage, height: 525)
        let lostSlides = hold.slides(lost)
        #expect(lostSlides)
        let got6 = hold.failed(lost)
        #expect(got6)
        #expect(hold.windowHeight(content: 72) == 72)

        let back = hold.begin(leaving: .settings, height: 72)
        let backSlides = hold.slides(back)
        #expect(backSlides)
        let got7 = hold.framed(back, at: 1)
        #expect(got7 == 0.25)
        #expect(hold.windowHeight(content: 300) == 300)
        let got8 = hold.end(lost, at: 2)
        #expect(got8 == false)
        #expect(hold.windowHeight(content: 40) == 72)
        let got9 = hold.end(back, at: 1.25)
        #expect(got9)
        #expect(hold.windowHeight(content: 40) == 40)
    }

    /// A second move while the first slides: the first's end lets nothing
    /// go, and the hold lasts a whole slide from the second's frame.
    @Test func backToBackMovesHoldUntilTheLastSlideEnds() {
        var hold = PanelSlideHold()
        let first = hold.begin(leaving: .usage, height: 525)
        let firstSlides = hold.slides(first)
        #expect(firstSlides)
        let got10 = hold.framed(first, at: 0.01)
        #expect(got10 != nil)
        let second = hold.begin(leaving: .settings, height: 300)
        let secondSlides = hold.slides(second)
        #expect(secondSlides)
        let got11 = hold.framed(first, at: 0.02)
        #expect(got11 == nil)
        let got12 = hold.framed(second, at: 0.2)
        #expect(got12 == 0.25)
        let got13 = hold.end(first, at: 0.26)
        #expect(got13 == false)
        #expect(hold.windowHeight(content: 72) == 525)
        let got14 = hold.end(second, at: 0.45)
        #expect(got14)
        #expect(hold.windowHeight(content: 72) == 72)
    }

    /// "다시 로그인" with the panel watching the flow: the flow's change sets
    /// off a layout before the slide's frame (the next main-queue turn). That
    /// layout draws the leaving usage screen at its 492pt, never the 292pt
    /// login screen without its slide; and measuring the login screen then
    /// takes 180 ms, so the hold runs 0.25 s from the frame.
    @Test func aLayoutBeforeTheSlidesFrameDrawsTheLeavingScreenAtItsHeight() {
        var hold = PanelSlideHold()
        let relogin = PanelScreen.relogin("a")
        let slide = hold.begin(leaving: .usage, height: 492)
        #expect(hold.drawn(relogin) == .usage)
        #expect(hold.windowHeight(content: 292) == 492)
        let early = hold.end(slide, at: 0.3)
        #expect(early == false)

        let slideSlides = hold.slides(slide)

        #expect(slideSlides)
        #expect(hold.drawn(relogin) == relogin)
        #expect(hold.windowHeight(content: 292) == 492)
        let wait = hold.framed(slide, at: 0.18)
        #expect(wait == 0.25)
        let before = hold.end(slide, at: 0.42)
        #expect(before == false)
        #expect(hold.windowHeight(content: 292) == 492)
        let ended = hold.end(slide, at: 0.43)
        #expect(ended)
        #expect(hold.windowHeight(content: 292) == 292)
    }

    /// A second move asked for before the first's frame: the screen still on
    /// the window is the one leaving, and only the second slide goes ahead.
    @Test func aSecondMoveBeforeTheFirstFrameLeavesFromTheScreenStillDrawn() {
        var hold = PanelSlideHold()
        let first = hold.begin(leaving: .usage, height: 492)
        let second = hold.begin(leaving: .settings, height: 492)
        #expect(hold.drawn(.account("a")) == .usage)
        let firstSlides = hold.slides(first)
        #expect(firstSlides == false)
        #expect(hold.drawn(.account("a")) == .usage)
        let secondSlides = hold.slides(second)
        #expect(secondSlides)
        #expect(hold.drawn(.account("a")) == .account("a"))
    }

    /// The panel opens or closes before the slide's frame: the screen
    /// navigated to is drawn at its own height, and the old slide does nothing.
    @Test func openingOrClosingBeforeTheFrameDropsTheLeavingScreen() {
        var hold = PanelSlideHold()
        let slide = hold.begin(leaving: .usage, height: 492)
        hold.cancel()
        #expect(hold.drawn(.relogin("a")) == .relogin("a"))
        #expect(hold.windowHeight(content: 292) == 292)
        let late = hold.slides(slide)
        #expect(late == false)
    }

    @Test func openingDropsAnyHold() {
        var hold = PanelSlideHold()
        let slide = hold.begin(leaving: .usage, height: 525)
        _ = hold.slides(slide)
        _ = hold.framed(slide, at: 0)
        hold.cancel()
        #expect(hold.windowHeight(content: 72) == 72)
        let got15 = hold.end(slide, at: 1)
        #expect(got15 == false)
    }

    // MARK: Clicks on the open popover's chip

    static let chip = CGRect(x: 0, y: 0, width: 110, height: 20)

    @Test(arguments: [
        (CGPoint(x: 55, y: 10), true),
        (CGPoint(x: 3, y: 10), true),
        (CGPoint(x: 107, y: 10), true),
        // Corners off the capsule.
        (CGPoint(x: 1, y: 1), false),
        (CGPoint(x: 109, y: 19), false),
        (CGPoint(x: 1, y: 19), false),
    ] as [(CGPoint, Bool)])
    func onlyTheCapsuleTakesTheClick(point: CGPoint, takes: Bool) {
        #expect(PanelClickMap.chipTakes(point, bounds: Self.chip, visible: Self.chip) == takes)
    }

    /// The click is judged on the path the chip is drawn with, at every
    /// quarter point of a 110x20 chip.
    @Test func theChipTakesAClickExactlyOnThePathItIsDrawnWith() {
        let path = PanelClickMap.chipPath(in: Self.chip)
        var mismatches: [CGPoint] = []
        for x in stride(from: CGFloat(0), to: 110, by: 0.25) {
            for y in stride(from: CGFloat(0), to: 20, by: 0.25) {
                let point = CGPoint(x: x, y: y)
                if PanelClickMap.chipTakes(point, bounds: Self.chip, visible: Self.chip) != path.contains(point) {
                    mismatches.append(point)
                }
            }
        }
        #expect(mismatches.isEmpty)
        #expect(path.contains(CGPoint(x: 1, y: 1)) == false)
        #expect(path.contains(CGPoint(x: 55, y: 10)))
    }

    /// The scroll area shows only the chip's upper 10pt.
    @Test func aPartScrolledOutOfSightDoesNotTakeTheClick() {
        let shown = CGRect(x: 0, y: 10, width: 110, height: 10)
        #expect(PanelClickMap.chipTakes(CGPoint(x: 55, y: 5), bounds: Self.chip, visible: shown) == false)
        #expect(PanelClickMap.chipTakes(CGPoint(x: 55, y: 15), bounds: Self.chip, visible: shown))
        #expect(PanelClickMap.chipTakes(CGPoint(x: 55, y: 10), bounds: Self.chip, visible: .zero) == false)
    }

    /// Off the capsule the click is one in the panel: the first only closes
    /// the popover and goes no further, the next reaches what it lands on.
    @Test func aClickOffTheCapsuleClosesThePopoverFirstAndActsNext() {
        let off = PanelClickMap.chipTakes(CGPoint(x: 1, y: 1), bounds: Self.chip, visible: Self.chip)
        let place: PanelClick = off ? .onOpenChip : .inPanel
        #expect(place.outcome(popoverOpen: true) == .closePopoverOnly)
        #expect(place.outcome(popoverOpen: false) == .deliver)
    }
}
