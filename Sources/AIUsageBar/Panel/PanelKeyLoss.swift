import AppKit
import UsageCore

/// What the Usage Panel does once a window of this app stopped being key
/// (spec 4.8 닫기). The panel borrows the keys from the frontmost app without
/// bringing this app forward, and that app can take them back with no click
/// anywhere: the panel would stay up taking no keys, Esc included. So keys
/// that left the app close it the way an outside click does. Keys that went to
/// another window of the app (a popover, an alert) keep it, as do the folder
/// picker holding it open and a login screen, whose own "브라우저 열기" sends
/// the keys to the browser while its code and progress must stay in sight.
/// A login screen going does not judge the keys again: a panel open as its
/// login ends stays open, and closes on the next outside click or resign.
/// The login screen's exception is the screen the keys moved on, not the one
/// shown when the judgement runs: a resign on the login screen judged after
/// the login ended (the next turn, a press's grace) keeps the panel.
enum PanelKeyLoss: Equatable {
    case close
    case keepOpen
    /// A mouse press is under way: the click's own paths (outside click,
    /// the item's toggle, a click in the panel making it key again) act on
    /// it first, and the keys are judged again once it is released.
    case afterPress
    /// The panel is not up, or is key again.
    case none

    struct Facts {
        /// Shown and not fading out.
        var panelOpen: Bool
        var panelIsKey: Bool
        /// Some window of this app is key.
        var keyInApp: Bool
        var heldOpen: Bool
        var screen: PanelScreen
        var mousePressed: Bool
    }

    static func outcome(_ facts: Facts) -> PanelKeyLoss {
        guard facts.panelOpen, !facts.panelIsKey else { return .none }
        if facts.keyInApp || facts.heldOpen || facts.screen.isLogin { return .keepOpen }
        return facts.mousePressed ? .afterPress : .close
    }
}

/// Watches every window of the app resigning key while the panel is open
/// and closes the panel when `PanelKeyLoss` says so. The judgement waits for
/// the next turn of the main loop: a window resigns before the next one
/// becomes key, so inside the notification the app has no key window even
/// when the keys only moved within it.
///
/// Keys moving during a mouse press wait
/// for the last button's release and then `PanelPress.grace`, so the click's
/// own paths act first. The press is taken from the button state as the keys
/// move (`keysMoved`): its mouse-up can come before the deferred judgement,
/// which would then see no press at all.
@MainActor
final class PanelKeyWatch {
    /// How often the button state is read while a press is waited on. The
    /// session tap's mouse-up is the quick way to learn of the release; this
    /// covers the tap not being made or missing the mouse-up.
    static let releasePoll: TimeInterval = 0.05

    private let facts: () -> PanelKeyLoss.Facts
    private let onClose: () -> Void
    private let center: NotificationCenter
    private var observer: NSObjectProtocol?
    /// Reads the button state until the awaited press is released.
    private var releaseWatch: Timer?
    private var awaitsRelease: Bool { releaseWatch != nil }
    private var recheck: Timer?
    /// The screen shown as the keys last moved, which every judgement of
    /// that move reads in place of the screen shown then.
    private var movedOn: PanelScreen?
    /// A window that gave up keys it held from before (`PanelMotion.show`).
    /// Its resign can be posted after this watch started and is not the keys
    /// leaving the panel opened now, so it is skipped until the window is
    /// key again: it cannot resign before that.
    private var dropped: ObjectIdentifier?
    private var becameKey: NSObjectProtocol?

    init(center: NotificationCenter = .default, facts: @escaping () -> PanelKeyLoss.Facts, onClose: @escaping () -> Void) {
        self.center = center
        self.facts = facts
        self.onClose = onClose
        // No queue: a resign posted on the main thread is handled inside the
        // notification, while the press it fell in is still down. One posted
        // on another thread is handed to the main thread.
        observer = center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) { [weak self] note in
            let window = note.object.map { ObjectIdentifier($0 as AnyObject) }
            Self.onMain { self?.keysMoved(from: window) }
        }
    }

    /// `window` gave up the keys it held as this opening put it up.
    func skipsResign(of window: NSWindow) {
        dropped = ObjectIdentifier(window)
        if let becameKey { center.removeObserver(becameKey) }
        becameKey = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil) { [weak self] _ in
            Self.onMain { self?.dropped = nil }
        }
    }

    private nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
    }

    /// A press or a grace is still to run out before the keys are judged.
    var isWaiting: Bool { awaitsRelease || recheck != nil }

    /// A mouse button came up. Keys that moved during the press are judged
    /// once the last button is up and the item's action, which follows the
    /// mouse-up, has had `PanelPress.grace`. A button still down keeps the
    /// wait; the poll sees it come up should no mouse-up follow.
    func released() {
        guard awaitsRelease, observer != nil, !facts().mousePressed else { return }
        releaseWatch?.invalidate()
        releaseWatch = nil
        recheck?.invalidate()
        recheck = Self.timer(after: PanelPress.grace) { [weak self] in
            self?.recheck = nil
            self?.judge()
        }
    }

    func stop() {
        if let observer { center.removeObserver(observer) }
        observer = nil
        if let becameKey { center.removeObserver(becameKey) }
        becameKey = nil
        recheck?.invalidate()
        recheck = nil
        releaseWatch?.invalidate()
        releaseWatch = nil
    }

    /// Every judgement starts here: the press under way now is taken at
    /// once, and the keys are read on the next turn.
    private func keysMoved(from window: ObjectIdentifier?) {
        guard observer != nil else { return }
        if let dropped, window == dropped { return }
        let now = facts()
        movedOn = now.screen
        if now.mousePressed { awaitRelease() }
        judgeNextTurn()
    }

    private func judgeNextTurn() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                // A press or its grace still running judges when it ends.
                guard let self, !self.isWaiting else { return }
                self.judge()
            }
        }
    }

    /// A new press restarts the wait, a grace already running included.
    private func awaitRelease() {
        recheck?.invalidate()
        recheck = nil
        guard releaseWatch == nil else { return }
        let timer = Timer(timeInterval: Self.releasePoll, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.facts().mousePressed else { return }
                self.released()
            }
        }
        // The item's button tracks its press in the event tracking mode.
        RunLoop.main.add(timer, forMode: .common)
        releaseWatch = timer
    }

    private func judge() {
        guard observer != nil else { return }
        var now = facts()
        if let movedOn { now.screen = movedOn }
        switch PanelKeyLoss.outcome(now) {
        case .close: onClose()
        case .afterPress: awaitRelease()
        case .keepOpen, .none: break
        }
    }

    private static func timer(after seconds: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { fire() }
        }
        // The item's button tracks its press in the event tracking mode.
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
