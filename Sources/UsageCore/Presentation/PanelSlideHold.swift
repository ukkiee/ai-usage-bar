import CoreGraphics
import Foundation

/// The Usage Panel's least height and the screen it draws while a slide
/// between screens runs (spec 4.15 패널 화면 전환, AC-14): the leaving
/// screen's height, so the window is never cut down under content still
/// sliding out and both screens move only sideways.
///
/// A slide starts the moment the move is asked for (`begin`). Until its
/// slide frame goes on the window (`slides`), the leaving screen is the one
/// drawn, at its own height: a layout that runs in between (the panel's
/// observation, a popover, the clock) must not put the next screen on the
/// window without its slide. The hold then lasts one whole transition from
/// the moment the slide's frame is on the window, not from when the slide was
/// asked for: measuring the next screen can take a good part of the
/// transition. A slide whose frame cannot be measured does not slide, so it
/// holds nothing. Only the latest slide acts; an earlier one's end changes
/// nothing.
public struct PanelSlideHold: Equatable, Sendable {
    public static let duration: TimeInterval = 0.25

    /// The least height now; nil when no slide holds one.
    public private(set) var height: CGFloat?
    /// The screen still on the window while a slide waits for its frame.
    public private(set) var leaving: PanelScreen?
    private var slide = 0
    /// When the latest slide's hold may end; nil until its frame is on the window.
    private var endsAt: TimeInterval?

    public init() {}

    /// A move from `screen`, drawn `height` tall, is asked for; returns the
    /// slide's number. A move asked for before the previous one's frame went
    /// on the window leaves from the screen still drawn, not from the one the
    /// previous move was going to.
    public mutating func begin(leaving screen: PanelScreen, height leavingHeight: CGFloat) -> Int {
        height = max(height ?? 0, leavingHeight)
        leaving = leaving ?? screen
        slide += 1
        endsAt = nil
        return slide
    }

    /// The screen to draw while `shown` is the one navigated to.
    public func drawn(_ shown: PanelScreen) -> PanelScreen {
        leaving ?? shown
    }

    /// The slide's frame is about to go on the window: from here the next
    /// screen is drawn, sliding in. Returns whether `slide` is still the
    /// latest; an earlier one leaves the leaving screen to the latest.
    public mutating func slides(_ slide: Int) -> Bool {
        guard slide == self.slide else { return false }
        leaving = nil
        return true
    }

    /// The slide's frame went on the window at `now`: returns how long to wait
    /// before `end`, or nil for a slide that is no longer the latest.
    public mutating func framed(_ slide: Int, at now: TimeInterval) -> TimeInterval? {
        guard slide == self.slide else { return nil }
        endsAt = now + Self.duration
        return Self.duration
    }

    /// The slide's frame could not be measured: the hold ends at once.
    /// Returns whether it was the latest slide, and the panel must fit again.
    public mutating func failed(_ slide: Int) -> Bool {
        guard slide == self.slide else { return false }
        height = nil
        leaving = nil
        endsAt = nil
        return true
    }

    /// Ends the latest slide's hold once its transition has run from its
    /// frame. Returns whether it ended, and the panel must fit again.
    public mutating func end(_ slide: Int, at now: TimeInterval) -> Bool {
        // A timer may fire a hair early.
        guard slide == self.slide, leaving == nil, let endsAt, now >= endsAt - 0.005 else { return false }
        height = nil
        self.endsAt = nil
        return true
    }

    /// The panel opens or closes: no slide holds it, and no earlier slide's
    /// step acts.
    public mutating func cancel() {
        height = nil
        leaving = nil
        endsAt = nil
        slide += 1
    }

    /// The window's height for content `content` tall.
    public func windowHeight(content: CGFloat) -> CGFloat {
        max(content, height ?? 0)
    }
}
