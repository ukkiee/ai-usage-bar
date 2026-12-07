import AppKit
import SwiftUI
import UsageCore

/// What the panel asks the engine for from a Reset Credit chip. The app only
/// shows credits, so there is nothing here that could spend one.
struct ResetCreditActions {
    /// Opening a chip's popover: `UsageEngine.loadResetCredits`.
    var load: (_ account: String) -> Void = { _ in }
}

/// The popover over a Reset Credit chip, at most one at a time. It is an
/// NSPopover the app closes itself (`applicationDefined`): `PanelController`
/// closes it on Esc, on a click in the panel off its chip, and with the
/// panel, and treats a click inside it as a click in the panel.
@MainActor
final class ResetCreditsController: NSObject, NSPopoverDelegate {
    /// The Account whose popover is up.
    private(set) var open: String?
    /// The Account's chip line as the panel shows it now; nil once it has none.
    var line: (String) -> PanelResetCredits? = { _ in nil }
    /// Draws the panel again, so the chip shows whether it is open.
    var relayout: () -> Void = {}
    private let actions: ResetCreditActions
    private var anchors: [String: WeakView] = [:]
    private var popover: NSPopover?
    private var content: NSHostingController<ResetCreditPopoverView>?
    /// The Account whose open popover has not asked for its list yet.
    private var unread: String?

    private struct WeakView {
        weak var view: NSView?
    }

    init(actions: ResetCreditActions) {
        self.actions = actions
        super.init()
    }

    var isOpen: Bool { open != nil }

    /// A chip's view on screen, which its popover points at.
    func anchor(_ account: String, view: NSView) {
        anchors[account] = WeakView(view: view)
    }

    func toggle(_ account: String) {
        if open == account {
            close()
            return relayout()
        }
        close()
        guard let line = line(account), line.canExpand,
              let anchor = anchors[account]?.view, let window = anchor.window, window.isVisible,
              anchor.visibleRect.intersects(anchor.bounds) else { return relayout() }
        // The panel is measured and drawn with the chip pressed before the
        // popover opens, so that work does not take frames from the opening.
        open = account
        relayout()
        guard anchors[account]?.view === anchor, anchor.window != nil else {
            open = nil
            return relayout()
        }
        if !show(account, line: line, anchor: anchor) {
            open = nil
            relayout()
        }
    }

    private func show(_ account: String, line: PanelResetCredits, anchor: NSView) -> Bool {
        let content = NSHostingController(rootView: ResetCreditPopoverView(line: line))
        // Sized by `fit` alone: the hosting controller's own size changes
        // reach the popover animated, which unrolls the rows downward.
        content.sizingOptions = []
        let popover = NSPopover()
        popover.contentViewController = content
        popover.contentSize = Self.size(of: content)
        popover.behavior = .applicationDefined
        popover.delegate = self
        let motion = ResetCreditPopoverMotion.opening(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        popover.animates = motion == .growFromTail
        // Above the chip, its tail pointing down at it. The content is as tall
        // as the list it will hold (`ResetCreditPopoverMotion.rowSlots`), so
        // the one size it opens with is the one it keeps.
        let edge: NSRectEdge = switch ResetCreditPopoverMotion.chipTopEdge(anchorIsFlipped: anchor.isFlipped) {
        case .maxY: .maxY
        case .minY: .minY
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
        // Only a popover on screen is open and reads the list: a chip scrolled
        // out of view or a panel going away shows nothing and asks for nothing.
        guard popover.isShown else {
            popover.delegate = nil
            popover.close()
            return false
        }
        if motion == .fadeOnly, let window = content.view.window {
            window.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = ResetCreditPopoverMotion.fadeDuration
                window.animator().alphaValue = 1
            }
        }
        self.popover = popover
        self.content = content
        unread = account
        // Read once the opening has ended (`popoverDidShow`), at most
        // `readStartLimit` from now should that never come.
        DispatchQueue.main.asyncAfter(deadline: .now() + ResetCreditPopoverMotion.readStartLimit) { [weak self, weak popover] in
            guard let self, let popover, popover === self.popover else { return }
            self.read()
        }
        return true
    }

    /// Asks for the open popover's list, once.
    private func read() {
        guard let account = unread, account == open else { return }
        unread = nil
        actions.load(account)
    }

    func popoverDidShow(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        read()
    }

    /// Draws the open popover from the line as it is now (the list read, a
    /// read that failed), or closes it once its chip has gone or cannot open.
    func refresh() {
        guard let open else { return }
        guard let line = line(open), line.canExpand, anchors[open]?.view?.window != nil else { return close() }
        content?.rootView = ResetCreditPopoverView(line: line)
        fit()
    }

    /// Gives the popover its content's height at once. The tail stays on the
    /// chip, so only the top edge moves, up for a longer list.
    private func fit() {
        guard let popover, let content else { return }
        let size = Self.size(of: content)
        guard size != popover.contentSize else { return }
        let animates = popover.animates
        popover.animates = ResetCreditPopoverMotion.animatesResize
        popover.contentSize = size
        popover.animates = animates
    }

    private static func size(of content: NSHostingController<ResetCreditPopoverView>) -> NSSize {
        let width = ResetCreditPopoverView.width
        let fitted = content.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude))
        return NSSize(width: width, height: ceil(fitted.height))
    }

    /// The open popover's window on screen.
    var frame: NSRect? { popover?.contentViewController?.view.window?.frame }

    func close() {
        let closing = popover
        popover = nil
        content = nil
        open = nil
        unread = nil
        closing?.close()
    }

    /// The popover's own window: a click there is a click in the panel.
    func owns(_ window: NSWindow?) -> Bool {
        guard let window, let shown = popover?.contentViewController?.view.window else { return false }
        return window === shown
    }

    /// A mouse-down on the open popover's chip as it shows, which then
    /// closes it itself: on its capsule and not scrolled out of sight.
    func landsOnOpenChip(_ event: NSEvent) -> Bool {
        guard let open, let view = anchors[open]?.view, let window = view.window, event.window === window else { return false }
        return PanelClickMap.chipTakes(view.convert(event.locationInWindow, from: nil), bounds: view.bounds, visible: view.visibleRect)
    }

    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        popover = nil
        content = nil
        open = nil
        unread = nil
        relayout()
    }
}
