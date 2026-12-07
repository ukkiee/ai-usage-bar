import AppKit
import SwiftUI
import UsageCore

/// Stands in for `UsagePanel` (app target, not built here) as far as Esc
/// goes, and counts the keys that reach the window at all.
private final class CardKeysPanelStandIn: NSPanel {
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
private func cardKeysTree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(cardKeysTree)
}

/// The "계정 제거" card cancelled with Return, then Esc, then the card opened
/// again and cancelled with Return (and keypad Enter): each cancel closes the
/// card without saving anything, the Esc after it closes the panel, and the
/// card's Return never reaches the window. Return and Esc on the card go one
/// way, through the card's own key monitor, before the window sees them.
@MainActor
func checkCardReturn() {
    _ = NSApplication.shared
    let row = Fixed.settings().accounts[1]
    let confirmation = Fixed.removal(row)
    var writes: [String] = []
    var actions = SettingsActions()
    actions.setName = { _, name in writes.append("name \(name)") }
    actions.setBadge = { _, badge in writes.append("badge \(badge)") }
    actions.setShown = { _, on in writes.append("shown \(on)") }
    actions.setModelLimit = { _, id, on in writes.append("limit \(id) \(on)") }
    actions.relogin = { _ in writes.append("relogin") }
    actions.removalConfirmation = { _ in confirmation }
    actions.remove = { _, trash in writes.append("remove \(trash)"); return nil }
    let content = AccountScreenView(row: row, actions: actions, confirming: confirmation)
    let hosting = NSHostingView(rootView: SubscreenView(title: row.name, content: AnyView(content)))
    let panel = CardKeysPanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    defer { panel.contentView = nil }
    panel.contentView = hosting
    hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: 600)
    func settle(_ seconds: Double = 0.06) {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        hosting.layoutSubtreeIfNeeded()
    }
    settle()
    // The screen under a card is off (`SubscreenView`): its name field
    // stands for whether the card is up.
    func nameField() -> NSTextField? { cardKeysTree(hosting).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable } }
    func cardShown() -> Bool { nameField()?.isEnabled == false }
    guard nameField() != nil else { return measureFailures.append("card return: no name field") }
    // As in `checkCardEscape`: the application hands a key to its key window
    // once its local monitors let it through, and this unseen panel is never
    // that window, so a key no monitor took goes to the panel as the
    // application would send it (key equivalents first).
    var reached = false
    let note = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        if event.windowNumber == panel.windowNumber { reached = true }
        return event
    }
    defer { if let note { NSEvent.removeMonitor(note) } }
    var toWindow: [String] = []
    func press(_ name: String, _ letter: String, _ code: UInt16) {
        guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                          context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code),
              let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                        context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code) else { return }
        reached = false
        let wasUp = cardShown()
        NSApp.sendEvent(down)
        settle()
        if reached, !(wasUp && !cardShown()) {
            if wasUp { toWindow.append(name) }
            if !panel.performKeyEquivalent(with: down) { panel.sendEvent(down) }
        }
        settle()
        panel.sendEvent(up)
        settle(0.3)
    }
    var steps: [String] = []
    func step(_ label: String, card: Bool, escapes: Int) {
        let line = "\(label): card \(cardShown()) panel Esc \(panel.escapes)"
        steps.append(line)
        if cardShown() != card || panel.escapes != escapes {
            measureFailures.append("card return \(line) (want card \(card), Esc \(escapes))")
        }
    }
    func reopen() {
        // "계정 제거" is the screen's one AppKit-drawn button.
        cardKeysTree(hosting).lazy.compactMap { $0 as? NSButton }.first?.performClick(nil)
        settle()
    }
    step("start", card: true, escapes: 0)
    press("Return", "\r", 36)
    step("Return", card: false, escapes: 0)
    press("Esc", "\u{1b}", 53)
    step("Esc after Return", card: false, escapes: 1)
    reopen()
    step("reopened", card: true, escapes: 1)
    press("Return", "\r", 36)
    step("Return on reopened", card: false, escapes: 1)
    reopen()
    press("Enter", "\u{3}", 76)
    step("keypad Enter", card: false, escapes: 1)
    press("Esc", "\u{1b}", 53)
    step("Esc after Enter", card: false, escapes: 2)
    print("CARD_RETURN \(steps.joined(separator: "; ")) toWindow \(toWindow) writes \(writes)")
    if !toWindow.isEmpty { measureFailures.append("card return: \(toWindow) on the card reached the window instead of the card") }
    if !writes.isEmpty { measureFailures.append("card return: writes \(writes)") }
}
