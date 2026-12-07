import CoreGraphics
import Testing
import UsageCore

/// Where a mouse-down lands by its place on screen while the Usage Panel is
/// open (spec 4.8 닫기, AC-14). A 1440x900 main screen with a 24pt menu bar, and a
/// 1920x1080 screen to its left whose menu bar hides itself.
@Suite struct MenuBarClickTests {
    static let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    static let side = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
    static let item = CGRect(x: 1200, y: 876, width: 60, height: 24)
    static let panel = CGRect(x: 1000, y: 300, width: 380, height: 570)

    static func map(popover: CGRect? = nil) -> PanelClickMap {
        PanelClickMap(
            popover: popover,
            panel: panel,
            items: PanelClickMap.itemAreas(item: item, itemScreen: main, screens: [main, side]),
            menuBars: PanelClickMap.menuBars(
                screens: [
                    (frame: main, visible: CGRect(x: 0, y: 0, width: 1440, height: 876)),
                    (frame: side, visible: side),
                ],
                thickness: 24
            )
        )
    }

    @Test(arguments: [
        CGPoint(x: 600, y: 888),      // the menu bar's empty middle
        CGPoint(x: 700, y: 900),      // the very top row of the screen
        CGPoint(x: 40, y: 888),       // another app's menu title
        CGPoint(x: 1300, y: 888),     // another menu-bar item
        CGPoint(x: -1000, y: 1080),   // the other screen's top row, its menu bar hidden
        CGPoint(x: -1000, y: 1060),   // the other screen's menu bar, off this app's item
    ])
    func aClickOnTheMenuBarOffTheItemClosesThePanel(point: CGPoint) {
        let place = Self.map().place(of: point)
        #expect(place == .onMenuBar)
        #expect(place.outcome(popoverOpen: false) == .closePanel)
        #expect(place.outcome(popoverOpen: true) == .closePanel)
    }

    @Test(arguments: [
        CGPoint(x: 1230, y: 888),     // this app's item
        CGPoint(x: -210, y: 1068),    // the same item in the other screen's menu bar
    ])
    func aClickOnTheItemIsLeftToItsToggle(point: CGPoint) {
        let place = Self.map().place(of: point)
        #expect(place == .onItem)
        #expect(place.outcome(popoverOpen: true) == .deliver)
    }

    /// The item is its frame exactly: half a point off either end is the
    /// menu bar, and closes the panel.
    @Test(arguments: [
        (CGPoint(x: 1260.5, y: 888), PanelClick.onMenuBar),
        (CGPoint(x: 1199.5, y: 888), PanelClick.onMenuBar),
        (CGPoint(x: 1259.5, y: 888), PanelClick.onItem),
        (CGPoint(x: 1200, y: 888), PanelClick.onItem),
        (CGPoint(x: 1230, y: 875.5), PanelClick.outside),
    ] as [(CGPoint, PanelClick)])
    func aPressJustOffTheItemIsNotTheItems(point: CGPoint, place: PanelClick) {
        #expect(Self.map().place(of: point) == place)
    }

    @Test func aClickInThePanelIsThePanels() {
        #expect(Self.map().place(of: CGPoint(x: 1100, y: 500)) == .inPanel)
    }

    @Test func aClickInAPopoverOverTheMenuBarIsThePopovers() {
        let popover = CGRect(x: 500, y: 700, width: 272, height: 190)
        #expect(Self.map(popover: popover).place(of: CGPoint(x: 600, y: 888)) == .inPopover)
    }

    @Test func aClickElsewhereIsOutside() {
        let place = Self.map().place(of: CGPoint(x: 500, y: 400))
        #expect(place == .outside)
        #expect(place.outcome(popoverOpen: false) == .closePanel)
    }

    @Test func aTallerMenuBarCountsWhole() {
        let notched = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let bars = PanelClickMap.menuBars(
            screens: [(frame: notched, visible: CGRect(x: 0, y: 0, width: 1512, height: 945))],
            thickness: 24
        )
        let map = PanelClickMap(popover: nil, panel: nil, items: [], menuBars: bars)
        #expect(map.place(of: CGPoint(x: 300, y: 950)) == .onMenuBar)
        #expect(map.place(of: CGPoint(x: 300, y: 940)) == .outside)
    }

    @Test func anEventTapPointTurnsIntoScreenCoordinates() {
        let point = PanelClickMap.screenPoint(fromDisplay: CGPoint(x: 100, y: 5), primaryHeight: 900)
        #expect(point == CGPoint(x: 100, y: 895))
    }
}
