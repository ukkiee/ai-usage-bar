import CoreGraphics

/// The page on the Usage Panel's window, and the one to put on it next
/// (spec 4.15 패널 화면 전환, AC-14).
///
/// While a slide holds the leaving screen (`PanelSlideHold.leaving`), the
/// window keeps the page taken as the slide began (`begin`): the very page
/// value the window last drew, never one made again, so it slides out live
/// with the text, colours and height it had. A page made again from its
/// screen may read state that is gone by then (a login closed or done, an
/// Account removed, a flow emptied) and would slide out as something else.
/// A move the user asks for (the gear, ⌘,, ‹, a row) takes the page the
/// window drew last, a fit after a watched change included: that is what
/// the user saw. Only a move a watched change asks for, since it took the
/// screen away, takes the page the window had as that change was about to
/// land (`changeComing`): a fit in between may already have made the screen
/// again from the changed state. A fit in between that made the screen
/// while it still stood (the change only redrew it, a model row in, a
/// login waiting for its browser) takes its place: that is the last the window drew of
/// the screen the change then took away. Any other time, the page is made
/// afresh for the screen shown and the leaving page is let go.
public struct PanelShownPage<Page> {
    public struct Shown {
        public var screen: PanelScreen
        public var page: Page
        /// The page's height as its fit gave it.
        public var height: CGFloat
    }

    /// The page last put on the window.
    public private(set) var last: Shown?
    /// The leaving screen's page while a slide holds it.
    public private(set) var leaving: Shown?
    /// The page on the window as a watched change was about to land, or the
    /// last one made after it while its screen still stood, until the panel
    /// has acted on that change (`changeLanded`).
    public private(set) var beforeChange: Shown?

    public init() {}

    /// A watched change is about to land: the window still draws the page
    /// made before it.
    public mutating func changeComing() {
        beforeChange = last
    }

    /// The panel has acted on the change, moved or not.
    public mutating func changeLanded() {
        beforeChange = nil
    }

    /// A slide is asked for while `hold` is as it was before it;
    /// `byChange` when a watched change took the screen away. A move asked
    /// for while an earlier one still holds its leaving screen keeps that
    /// page: the window still shows it.
    public mutating func begin(hold: PanelSlideHold, byChange: Bool = false) {
        if hold.leaving != nil, leaving != nil { return }
        leaving = byChange ? (beforeChange ?? last) : last
    }

    /// The page to put on the window while `screen` is the one navigated to
    /// and `hold` runs; `make` makes a screen's page, its height, and
    /// whether the screen still stands: false when what it shows is gone (its
    /// Account left the list, its login closed) and the page is a stand-in.
    public mutating func next(_ screen: PanelScreen, hold: PanelSlideHold, make: (PanelScreen) -> (page: Page, height: CGFloat, stands: Bool)) -> Shown {
        let drawn = hold.drawn(screen)
        // A window that never showed the leaving screen (a fit that found no
        // spot) has nothing to keep; the leaving screen is made then.
        if hold.leaving == drawn, let last, last.screen == drawn {
            if let leaving, leaving.screen == drawn { return leaving }
            return last
        }
        leaving = nil
        let made = make(drawn)
        let shown = Shown(screen: drawn, page: made.page, height: made.height)
        last = shown
        if beforeChange != nil, made.stands { beforeChange = shown }
        return shown
    }
}
