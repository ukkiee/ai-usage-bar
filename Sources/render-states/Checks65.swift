import AppKit
import SwiftUI
import UsageCore

/// Stands in for `UsagePanel` (app target, not built here) as far as Esc
/// goes: Esc reaching the window, with or without a field editing, closes it.
private final class EscapePanelStandIn: NSPanel {
    var escapes = 0
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override func cancelOperation(_ sender: Any?) { escapes += 1 }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return cancelOperation(nil) }
        super.keyDown(with: event)
    }
}

@MainActor
private func viewTree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(viewTree)
}

@MainActor
private func spin() {
    RunLoop.current.run(until: Date().addingTimeInterval(0.06))
}

/// The "계정 제거" card and a real Esc keyDown sent through the application,
/// as a key pressed on the panel arrives (local monitors first, then the
/// window): the card goes, the panel stays, and nothing is saved. Without a
/// card Esc still closes the panel, and on a page sliding out it is the
/// panel's too.
@MainActor
func checkCardEscape() {
    _ = NSApplication.shared
    let row = Fixed.settings().accounts[1]
    let confirmation = Fixed.removal(row)
    enum Start { case cardUp, opened, noCard, cardUpLeaving }
    for start in [Start.cardUp, .opened, .noCard, .cardUpLeaving] {
        var writes: [String] = []
        var actions = SettingsActions()
        actions.setName = { _, name in writes.append("name \(name)") }
        actions.setBadge = { _, badge in writes.append("badge \(badge)") }
        actions.setShown = { _, on in writes.append("shown \(on)") }
        actions.setModelLimit = { _, id, on in writes.append("limit \(id) \(on)") }
        actions.relogin = { _ in writes.append("relogin") }
        actions.removalConfirmation = { _ in confirmation }
        actions.remove = { _, trash in writes.append("remove \(trash)"); return nil }
        let content = AccountScreenView(row: row, actions: actions, confirming: start == .cardUp || start == .cardUpLeaving ? confirmation : nil)
        let page = SubscreenView(title: row.name, content: AnyView(content))
            .environment(\.panelPageLeaving, start == .cardUpLeaving)
        let hosting = NSHostingView(rootView: page)
        let panel = EscapePanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.contentView = nil }
        panel.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: 600)
        hosting.layoutSubtreeIfNeeded()
        spin()
        // The screen under a card is off (`SubscreenView`): its name field
        // stands for whether the card is up.
        func nameField() -> NSTextField? { viewTree(hosting).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable } }
        guard nameField() != nil else { return measureFailures.append("card escape \(start): no name field") }
        func cardShown() -> Bool { nameField()?.isEnabled == false }
        if start == .opened {
            // "계정 제거" is the screen's one AppKit-drawn button.
            guard let open = viewTree(hosting).lazy.compactMap({ $0 as? NSButton }).first else {
                return measureFailures.append("card escape: no 계정 제거 button to press")
            }
            open.performClick(nil)
            spin()
        }
        let before = cardShown()
        panel.makeFirstResponder(nil)
        // The application hands a key to its key window once its local
        // monitors let it through; this unseen panel is never that window.
        // Monitors run in no fixed order, so this one only notes that the key
        // reached it, and the key goes to the panel unless a monitor took it,
        // which the card's cancel shows.
        var reached = false
        let note = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.windowNumber == panel.windowNumber { reached = true }
            return event
        }
        defer { if let note { NSEvent.removeMonitor(note) } }
        func key(_ letter: String, _ code: UInt16) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                               context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code) else { return }
            reached = false
            let up = cardShown()
            NSApp.sendEvent(event)
            spin()
            hosting.layoutSubtreeIfNeeded()
            if reached, !(up && !cardShown()) { panel.sendEvent(event) }
            spin()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            hosting.layoutSubtreeIfNeeded()
        }
        key("\u{1b}", 53)
        let after = cardShown()
        print("CARD_ESCAPE \(start) card \(before)->\(after) panelEscapes \(panel.escapes) writes \(writes)")
        let wanted: (card: Bool, escapes: Int) = switch start {
        case .cardUp, .opened: (false, 0)
        case .noCard: (false, 1)
        case .cardUpLeaving: (true, 1)
        }
        if before != (start != .noCard) || after != wanted.card || panel.escapes != wanted.escapes || !writes.isEmpty {
            measureFailures.append("card escape \(start): card \(before)->\(after), panel Esc \(panel.escapes) (want card \(wanted.card), Esc \(wanted.escapes)), writes \(writes)")
        }
    }
}
