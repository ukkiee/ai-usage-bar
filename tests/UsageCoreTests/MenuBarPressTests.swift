import CoreGraphics
import Testing
import UsageCore

/// A press on the menu bar strip around the Menu-Bar Item while the Usage
/// Panel is open (spec 4.8 닫기, AC-14 "자기 칸 바로 위·아래 띠"), with the
/// screens as measured on a three-display Mac: a 2560x1440 main screen whose
/// visible frame stops 31pt under its top, and two more whose visible frame
/// is the whole screen though the system draws a 30pt menu bar on each.
/// The item is 22pt tall (`NSStatusBar.system.thickness`) in the middle of
/// the 31pt bar, so 4.5pt of bar lies above and below it.
/// Not covered here: which paths deliver a real press (the tap, the monitors,
/// the item's action); this target has no AppKit.
@Suite struct MenuBarPressTests {
    static let main = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    static let right = CGRect(x: 2560, y: 155, width: 2056, height: 1285)
    static let left = CGRect(x: -1692, y: -1568, width: 1692, height: 3008)
    static let item = CGRect(x: 1900, y: 1413.5, width: 64, height: 22)
    static let panel = CGRect(x: 1742, y: 900, width: 380, height: 507)

    static var map: PanelClickMap {
        let screens = [main, right, left]
        return PanelClickMap(
            popover: nil,
            panel: panel,
            items: PanelClickMap.itemAreas(item: item, itemScreen: main, screens: screens),
            menuBars: PanelClickMap.menuBars(
                screens: [
                    (frame: main, visible: CGRect(x: 0, y: 79, width: 2560, height: 1330)),
                    (frame: right, visible: right),
                    (frame: left, visible: left),
                ],
                thickness: 22
            )
        )
    }

    /// The item's column of the menu bar: the system hands a press there to
    /// the item (B3: a press on the strip above the item opens the closed
    /// panel), so it is the item's own toggle that opens and closes.
    static let column: [CGPoint] = [
        CGPoint(x: 1930, y: 1440),    // the screen's top row over the item
        CGPoint(x: 1930, y: 1437.5),  // the strip above the item
        CGPoint(x: 1930, y: 1410),    // the strip below the item
        CGPoint(x: 1900, y: 1409),    // the column's bottom left corner
        CGPoint(x: 3986, y: 1440),    // the right screen's top row over its copy of the item
        CGPoint(x: 3986, y: 1411),    // the lower part of the right screen's 30pt menu bar, under the copy
        CGPoint(x: -630, y: 1440),    // the left screen's top row over its copy of the item
        CGPoint(x: -630, y: 1412),    // the lower part of the left screen's 30pt menu bar, under the copy
    ]

    @Test(arguments: column)
    func aPressInTheItemsColumnIsLeftToItsToggle(point: CGPoint) {
        let place = Self.map.place(of: point)
        #expect(place == .onItem)
        #expect(place.outcome(popoverOpen: false) == .deliver)
    }

    @Test(arguments: [
        CGPoint(x: 1970, y: 1424),    // the gap to the next item
        CGPoint(x: 1964, y: 1437.5),  // the strip just right of the item's column
        CGPoint(x: 1899, y: 1440),    // the top row just left of the item's column
        CGPoint(x: 1000, y: 1430),    // the menu bar's empty space
        CGPoint(x: 3000, y: 1411),    // the lower part of the right screen's 30pt menu bar
        CGPoint(x: -800, y: 1412),    // the lower part of the left screen's 30pt menu bar
        CGPoint(x: 4030, y: 1440),    // the right screen's top row off its copy of the item
    ])
    func aPressOnTheMenuBarOffTheItemsColumnClosesThePanel(point: CGPoint) {
        let place = Self.map.place(of: point)
        #expect(place == .onMenuBar)
        #expect(place.outcome(popoverOpen: false) == .closePanel)
    }

    @Test func aPressOnTheItemItselfIsLeftToItsToggle() {
        #expect(Self.map.place(of: CGPoint(x: 1930, y: 1424)) == .onItem)
    }

    /// One press in the item's column while the panel is open, followed the
    /// way the app does: a mouse-down the map sends to `.closePanel` closes
    /// at once and is remembered by its number (812), then the item's action
    /// comes on the mouse-up. The action's event may carry another number or
    /// none, so the panel must close once and never open again either way.
    @Test(arguments: [CGPoint(x: 1930, y: 1424)] + column, [Int64(812), 9001, 0, nil])
    func onePressInTheItemsColumnClosesTheOpenPanelOnce(point: CGPoint, actionPress: Int64?) {
        var press = PanelPress()
        var open = true
        var closes = 0
        var opens = 0
        if Self.map.place(of: point).outcome(popoverOpen: false) == .closePanel {
            open = false
            closes += 1
            press.closed(by: 812)
        }
        switch press.itemAction(press: actionPress, panelOpen: open) {
        case .close:
            open = false
            closes += 1
        case .open:
            open = true
            opens += 1
        case .none:
            break
        }
        #expect(closes == 1)
        #expect(opens == 0)
        #expect(!open)
    }

    /// With the panel closed nothing watches the menu bar; the item's action
    /// for a press in its column opens the panel.
    @Test(arguments: [Int64(812), nil])
    func aPressInTheItemsColumnOpensTheClosedPanel(actionPress: Int64?) {
        var press = PanelPress()
        #expect(press.itemAction(press: actionPress, panelOpen: false) == .open)
    }

    // MARK: One press, one close

    /// The tap closed the panel on the mouse-down; the item's action on the
    /// mouse-up of the same press must not open it again.
    @Test func thePressThatClosedThePanelDoesNotOpenItAgain() {
        var press = PanelPress()
        press.closed(by: 812)
        #expect(press.itemAction(press: 812, panelOpen: false) == .none)
    }

    /// The press the system gave the item alone, and the next one after a
    /// closing press, toggle.
    @Test func anyOtherPressTogglesThePanel() {
        var press = PanelPress()
        #expect(press.itemAction(press: 812, panelOpen: true) == .close)
        #expect(press.itemAction(press: 813, panelOpen: false) == .open)
        press.closed(by: 900)
        #expect(press.itemAction(press: 901, panelOpen: false) == .open)
    }

    /// A closing press is spent by its own mouse-up: the same number does
    /// not hold back a later action.
    @Test func aClosingPressHoldsBackOneActionOnly() {
        var press = PanelPress()
        press.closed(by: 812)
        #expect(press.itemAction(press: 812, panelOpen: false) == .none)
        #expect(press.itemAction(press: 812, panelOpen: false) == .open)
    }

    /// VoiceOver or the keyboard presses the item with no mouse press behind
    /// it, and a close with no number (another app's menu starting to track)
    /// remembers nothing.
    @Test func anActionWithoutAMousePressToggles() {
        var press = PanelPress()
        press.closed(by: 812)
        #expect(press.itemAction(press: nil, panelOpen: false) == .open)
        press.closed(by: nil)
        #expect(press.itemAction(press: 0, panelOpen: false) == .open)
        press.closed(by: 0)
        #expect(press.itemAction(press: 0, panelOpen: true) == .close)
    }}
