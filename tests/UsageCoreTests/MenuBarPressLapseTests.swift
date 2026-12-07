import Testing
import UsageCore

/// A press in the Menu-Bar Item's column while the Usage Panel is open is
/// left to the item's action (spec 4.8 닫기, AC-14). Should the system not
/// hand that press to the item (another screen's copy, say), the panel must
/// still close: once the press is released and a short wait passes with no
/// action, it closes, and that same press does not open it again.
@Suite struct MenuBarPressLapseTests {
    @Test func aColumnPressTheItemNeverGetsClosesThePanelAfterItsRelease() {
        var press = PanelPress()
        press.pressedItem(812)
        #expect(press.released(at: 10) == 10 + PanelPress.grace)
        #expect(press.lapse(at: 10 + PanelPress.grace / 2) == .keep)
        #expect(press.lapse(at: 10 + PanelPress.grace) == .close(press: 812))
        #expect(press.lapse(at: 20) == .keep)
    }

    @Test func theItemsActionInTimeLeavesTheCloseToItsToggle() {
        var press = PanelPress()
        press.pressedItem(812)
        #expect(press.released(at: 10) != nil)
        #expect(press.itemAction(press: 9001, panelOpen: true) == .close)
        #expect(press.lapse(at: 10 + PanelPress.grace) == .keep)
    }

    /// Holding the press on the item or its column is no lapse: only the
    /// release starts the wait.
    @Test func aHeldPressWaitsForItsRelease() {
        var press = PanelPress()
        press.pressedItem(812)
        #expect(press.lapse(at: 100) == .keep)
        #expect(press.released(at: 100) == 100 + PanelPress.grace)
        #expect(press.lapse(at: 100 + PanelPress.grace) == .close(press: 812))
    }

    @Test func aReleaseWithNoColumnPressSetsNoWait() {
        var press = PanelPress()
        #expect(press.released(at: 10) == nil)
        #expect(press.lapse(at: 20) == .keep)
    }

    /// The lapse closed the panel and the app remembers that press; its
    /// action arriving late does not open the panel again.
    @Test func aLateActionAfterTheLapseDoesNotReopen() {
        var press = PanelPress()
        press.pressedItem(812)
        _ = press.released(at: 10)
        guard case .close(let number) = press.lapse(at: 11) else {
            Issue.record("no lapse")
            return
        }
        press.closed(by: number)
        #expect(press.itemAction(press: 812, panelOpen: false) == .none)
    }

    /// The keys leaving the app close the panel while a column press waits for
    /// the item's action: that action must not open the panel again, and a
    /// later click on the item still opens it.
    @Test func aPanelClosedOnKeyLossDuringAColumnPressStaysClosed() {
        var press = PanelPress()
        press.pressedItem(31)
        #expect(press.released(at: 10) != nil)
        press.closed(by: press.columnPress)
        #expect(press.itemAction(press: 31, panelOpen: false) == .none)
        #expect(press.itemAction(press: 32, panelOpen: false) == .open)
    }

    /// With no session tap the event monitors alone see a press in the
    /// item's column; the keys leaving the app then close the panel, and the
    /// late action of that press must not open it again.
    @Test func aColumnPressOnlyTheMonitorsSawIsRememberedForAKeyLossClose() {
        var press = PanelPress()
        #expect(press.mouseDown(on: .onItem, seenBy: .eventMonitor, press: 31) == false)
        #expect(press.columnPress == 31)
        press.closed(by: press.columnPress)
        #expect(press.itemAction(press: 31, panelOpen: false) == .none)
        #expect(press.itemAction(press: 32, panelOpen: false) == .open)
    }

    /// Which path closes on a mouse-down: the session tap only on a menu bar
    /// off the column, the monitors anywhere off the column and the panel's
    /// own judging. Neither closes for a press in the column.
    @Test func mouseDownClosesByPlaceAndPath() {
        let closingForTap: [PanelClick] = [.onMenuBar]
        let closingForMonitor: [PanelClick] = [.onMenuBar, .outside, .inPanel, .inPopover, .onOpenChip]
        for place in [PanelClick.inPopover, .onOpenChip, .inPanel, .onItem, .onMenuBar, .outside] {
            var press = PanelPress()
            #expect(press.mouseDown(on: place, seenBy: .sessionTap, press: 5) == closingForTap.contains(place))
            var other = PanelPress()
            #expect(other.mouseDown(on: place, seenBy: .eventMonitor, press: 5) == closingForMonitor.contains(place))
            #expect(other.columnPress == (place == .onItem ? 5 : nil))
        }
    }

    /// The tap and a monitor both see one press, the monitor possibly after
    /// the tap's mouse-up: seeing it again keeps its release and its lapse.
    @Test func aColumnPressSeenTwiceKeepsItsRelease() {
        var press = PanelPress()
        press.pressedItem(31)
        #expect(press.released(at: 10) == 10 + PanelPress.grace)
        press.pressedItem(31)
        #expect(press.lapse(at: 10 + PanelPress.grace) == .close(press: 31))
    }

    @Test func noColumnPressGivesNoneToRemember() {
        var press = PanelPress()
        #expect(press.columnPress == nil)
        press.pressedItem(0)
        #expect(press.columnPress == nil)
    }
}
