import AppKit

/// How the Usage Panel comes and goes: it opens by sliding down from `drop`
/// above its place while fading in, and closes by fading out. With the
/// system's Reduce Motion on, it only fades.
@MainActor
enum PanelMotion {
    static let openDuration: TimeInterval = 0.2
    static let closeDuration: TimeInterval = 0.15
    static let drop: CGFloat = 8

    static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Brings the window to `frame` at full alpha. A window still fading out
    /// where it opens turns back from where it is instead of starting over;
    /// with Reduce Motion it jumps to `frame` and only its alpha moves. One
    /// fading out elsewhere (another display, another place on this one)
    /// starts over at `frame`, so it never slides sideways or up.
    /// The window takes `frame`'s size at once and only its place moves, so
    /// the content never slides up or sideways while the height settles.
    /// `takesKeys`: as `show`, and so is the result.
    @discardableResult
    static func open(_ window: NSWindow, to frame: NSRect, reduceMotion: Bool, takesKeys: Bool, completion: @escaping @Sendable () -> Void) -> Bool {
        if !window.isVisible || !turnsBack(from: window.frame, to: frame) {
            window.alphaValue = 0
            window.setFrame(reduceMotion ? frame : frame.offsetBy(dx: 0, dy: drop), display: false)
            // The first frame shown must be the screen it opens on, not the one it closed on.
            window.contentView?.layoutSubtreeIfNeeded()
        } else if reduceMotion {
            window.setFrame(frame, display: true)
        } else {
            let top = window.frame.maxY
            window.setFrame(NSRect(x: window.frame.minX, y: top - frame.height, width: frame.width, height: frame.height), display: true)
        }
        let dropped = show(window, takesKeys: takesKeys)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = openDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
            if !reduceMotion { window.animator().setFrame(frame, display: true) }
        }, completionHandler: completion)
        return dropped
    }

    /// A window at `current` can reach `frame` by moving straight down: same
    /// left edge, its top at most `drop` above `frame`'s and not below it.
    static func turnsBack(from current: NSRect, to frame: NSRect) -> Bool {
        abs(current.minX - frame.minX) < 0.5 && current.maxY >= frame.maxY - 0.5 && current.maxY <= frame.maxY + drop + 0.5
    }

    /// Puts the window in front. An opening from the item takes the keys
    /// from the frontmost app, as a menu does. One the user did not ask for
    /// (a login ending, `PanelLoginEnd`) leaves them there: the window comes
    /// up over that app without becoming key and without bringing this app
    /// forward, and a click in it makes it key (`UsagePanel.sendEvent`).
    /// A window still key from before (fading out, not yet ordered out)
    /// gives the keys up first: ordering it out is how a window stops being
    /// key, and ordering it front again does not make it key. Returns whether
    /// it gave them up, so the key watch can tell that resign apart.
    @discardableResult
    static func show(_ window: NSWindow, takesKeys: Bool) -> Bool {
        if takesKeys {
            window.makeKeyAndOrderFront(nil)
            return false
        }
        let dropped = window.isKeyWindow
        if dropped { window.orderOut(nil) }
        window.orderFrontRegardless()
        return dropped
    }

    /// Fades the window out; `completion` runs when the fade ends or is cut short.
    static func close(_ window: NSWindow, completion: @escaping @Sendable () -> Void) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = closeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: completion)
    }
}
