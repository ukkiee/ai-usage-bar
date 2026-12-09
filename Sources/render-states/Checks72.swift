import AppKit
import SwiftUI
import UsageCore

/// Stands in for `UsagePanel` (app target, not built here) as far as Esc
/// goes.
private final class RemovingCardPanelStandIn: NSPanel {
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
private func removingCardTree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(removingCardTree)
}

/// The "계정 제거" card while its removal runs ("로그아웃하는 중…"): Return,
/// Esc and keypad Enter each leave the card up, never reach the window (so Esc
/// does not close the panel either) and save nothing (app-login spec 4.12-1).
/// The card's key monitor calls the card's cancel exactly when it keeps a key
/// from the window (`CardKeys`), so a key counts as taken when that cancel
/// ran and no monitor saw the key after it. Local monitors run in no fixed
/// order: a monitor of the check's own that runs before the card's sees a key
/// the card then takes, so seeing a key alone does not mean it went on.
@MainActor
func checkRemovingCardKeys() {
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
    actions.remove = { _ in writes.append("remove"); return nil }
    let content = AccountScreenView(row: row, actions: actions, confirming: confirmation, removing: true)
    var cancels = 0
    let counted = content.transformPreference(SubscreenOverlay.self) { card in
        guard let shown = card else { return }
        card = SubscreenCard(view: shown.view, cancel: { cancels += 1; shown.cancel() })
    }
    let hosting = NSHostingView(rootView: SubscreenView(title: row.name, content: AnyView(counted)))
    let panel = RemovingCardPanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
    func nameField() -> NSTextField? { removingCardTree(hosting).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable } }
    func cardShown() -> Bool { nameField()?.isEnabled == false }
    guard nameField() != nil else { return measureFailures.append("removing card keys: no name field") }
    // Cancels counted when the check's monitor last saw a key: below the
    // press's own count, the card's monitor ran first and let the key on.
    var seenAt: Int?
    let note = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        if event.windowNumber == panel.windowNumber { seenAt = cancels }
        return event
    }
    defer { if let note { NSEvent.removeMonitor(note) } }
    var toWindow: [String] = []
    func press(_ name: String, _ letter: String, _ code: UInt16) {
        guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                          context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code),
              let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                        context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code) else { return }
        let before = cancels
        seenAt = nil
        NSApp.sendEvent(down)
        settle()
        let taken = cancels > before && (seenAt.map { $0 == before } ?? true)
        if !taken {
            // Gone past the monitors: hand it to the panel as the application would.
            toWindow.append(name)
            if !panel.performKeyEquivalent(with: down) { panel.sendEvent(down) }
        }
        settle()
        panel.sendEvent(up)
        settle(0.3)
    }
    var steps: [String] = []
    func step(_ label: String) {
        let line = "\(label): card \(cardShown()) panel Esc \(panel.escapes)"
        steps.append(line)
        if !cardShown() || panel.escapes != 0 {
            measureFailures.append("removing card keys \(line) (want card true, Esc 0)")
        }
    }
    step("start")
    press("Return", "\r", 36)
    step("Return")
    press("Esc", "\u{1b}", 53)
    step("Esc")
    press("Enter", "\u{3}", 76)
    step("keypad Enter")
    print("REMOVING_CARD_KEYS \(steps.joined(separator: "; ")) toWindow \(toWindow) writes \(writes)")
    if !toWindow.isEmpty { measureFailures.append("removing card keys: \(toWindow) reached the window") }
    if !writes.isEmpty { measureFailures.append("removing card keys: writes \(writes)") }
}
