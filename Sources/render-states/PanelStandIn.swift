import AppKit

/// Stands in for `UsagePanel` (app target, not built here) as far as Esc
/// goes: Esc reaching the window, with or without a field editing, is
/// counted in `escapes` instead of closing it.
final class PanelStandIn: NSPanel {
    var escapes = 0
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override func cancelOperation(_ sender: Any?) { escapes += 1 }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return cancelOperation(nil) }
        super.keyDown(with: event)
    }
}

/// The view and every view under it, depth first.
@MainActor
func subviewTree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(subviewTree)
}
