import AppKit
import SwiftUI
import UsageCore

@MainActor
private func spin() {
    RunLoop.current.run(until: Date().addingTimeInterval(0.06))
}

/// The "Remove Account" card and a real Esc keyDown sent through the application,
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
        actions.remove = { _ in writes.append("remove"); return nil }
        let content = AccountScreenView(row: row, actions: actions, confirming: start == .cardUp || start == .cardUpLeaving ? confirmation : nil)
        let page = SubscreenView(title: row.name, content: AnyView(content))
            .environment(\.panelPageLeaving, start == .cardUpLeaving)
        let hosting = NSHostingView(rootView: page)
        let panel = PanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.contentView = nil }
        panel.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: 600)
        hosting.layoutSubtreeIfNeeded()
        spin()
        // The screen under a card is off (`SubscreenView`): its name field
        // stands for whether the card is up.
        func nameField() -> NSTextField? { subviewTree(hosting).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable } }
        guard nameField() != nil else { return measureFailures.append("card escape \(start): no name field") }
        func cardShown() -> Bool { nameField()?.isEnabled == false }
        if start == .opened {
            // "Remove Account" is the screen's one AppKit-drawn button.
            guard let open = subviewTree(hosting).lazy.compactMap({ $0 as? NSButton }).first else {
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

/// The "Remove Account" card cancelled with Return, then Esc, then the card opened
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
    actions.remove = { _ in writes.append("remove"); return nil }
    let content = AccountScreenView(row: row, actions: actions, confirming: confirmation)
    let hosting = NSHostingView(rootView: SubscreenView(title: row.name, content: AnyView(content)))
    let panel = PanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
    func nameField() -> NSTextField? { subviewTree(hosting).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable } }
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
        // "Remove Account" is the screen's one AppKit-drawn button.
        subviewTree(hosting).lazy.compactMap { $0 as? NSButton }.first?.performClick(nil)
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

/// The "Remove Account" card while its removal runs ("Signing out…"): Return,
/// Esc and keypad Enter each leave the card up, never reach the window (so Esc
/// does not close the panel either) and save nothing.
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
    let panel = PanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
    func nameField() -> NSTextField? { subviewTree(hosting).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable } }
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
