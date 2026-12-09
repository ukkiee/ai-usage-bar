import AppKit
import SwiftUI
import UsageCore

/// Stands in for `UsagePanel` (app target, not built here) as far as Esc
/// goes.
private final class PartialRemovalPanelStandIn: NSPanel {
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
private func partialRemovalTree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(partialRemovalTree)
}

/// The "계정 제거" card after a sign-out that worked and a Trash move that
/// did not ("로그아웃은 됐지만 휴지통으로 옮기지 못했어요", app-login spec 4.5,
/// AC-5): Return, Esc and keypad Enter each do what its one button "확인"
/// does, closing the ending (`SettingsActions.closeRemovalEnding`, which
/// takes the panel back to settings) exactly once for this Account, and
/// nothing else: no removal runs, nothing is saved, no key reaches the
/// window, so Esc leaves the panel open. A key counts as taken as in
/// `checkRemovingCardKeys`, by the card's cancel calls. The card stays up
/// here, as no panel moves off the screen; each key gets a card of its own.
@MainActor
func checkSignedOutNotMovedCardKeys() {
    _ = NSApplication.shared
    let row = Fixed.settings().accounts[1]
    let confirmation = Fixed.removal(row)
    var lines: [String] = []
    for (name, letter, code) in [("Return", "\r", UInt16(36)), ("Esc", "\u{1b}", UInt16(53)), ("Enter", "\u{3}", UInt16(76))] {
        var writes: [String] = []
        var closed: [String] = []
        var actions = SettingsActions()
        actions.setName = { _, name in writes.append("name \(name)") }
        actions.setBadge = { _, badge in writes.append("badge \(badge)") }
        actions.setShown = { _, on in writes.append("shown \(on)") }
        actions.setModelLimit = { _, id, on in writes.append("limit \(id) \(on)") }
        actions.relogin = { _ in writes.append("relogin") }
        actions.removalConfirmation = { _ in confirmation }
        actions.remove = { _ in writes.append("remove"); return nil }
        actions.removeWithoutSignOut = { _ in writes.append("removeWithoutSignOut"); return nil }
        // Forgotten by the removal: the app no longer offers the button.
        actions.offersRemoval = { _ in false }
        actions.closeRemovalEnding = { id in closed.append(id) }
        let content = AccountScreenView(row: row, actions: actions, confirming: confirmation, removalEnding: .signedOutNotMoved)
        var cancels = 0
        let counted = content.transformPreference(SubscreenOverlay.self) { card in
            guard let shown = card else { return }
            card = SubscreenCard(view: shown.view, cancel: { cancels += 1; shown.cancel() })
        }
        let hosting = NSHostingView(rootView: SubscreenView(title: row.name, content: AnyView(counted)))
        let panel = PartialRemovalPanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.contentView = nil }
        panel.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: 600)
        func settle(_ seconds: Double = 0.06) {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
            hosting.layoutSubtreeIfNeeded()
        }
        settle()
        func nameField() -> NSTextField? { partialRemovalTree(hosting).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable } }
        func cardShown() -> Bool { nameField()?.isEnabled == false }
        guard nameField() != nil else { return measureFailures.append("partial removal card keys: no name field") }
        if !cardShown() { measureFailures.append("partial removal card keys \(name): the card is not up at the start") }
        var seenAt: Int?
        let note = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.windowNumber == panel.windowNumber { seenAt = cancels }
            return event
        }
        defer { if let note { NSEvent.removeMonitor(note) } }
        guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                          context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code),
              let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                        context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code) else { continue }
        seenAt = nil
        NSApp.sendEvent(down)
        settle()
        let taken = cancels == 1 && (seenAt.map { $0 == 0 } ?? true)
        var reached = false
        if !taken {
            reached = true
            if !panel.performKeyEquivalent(with: down) { panel.sendEvent(down) }
        }
        settle()
        panel.sendEvent(up)
        settle(0.3)
        let line = "\(name): cancels \(cancels) closed \(closed) panel Esc \(panel.escapes) toWindow \(reached) writes \(writes)"
        lines.append(line)
        if cancels != 1 || closed != [row.id] || panel.escapes != 0 || reached || !writes.isEmpty {
            measureFailures.append("partial removal card keys \(line) (want cancels 1, closed [\(row.id)], Esc 0, toWindow false, writes [])")
        }
    }
    print("SIGNED_OUT_NOT_MOVED_CARD_KEYS \(lines.joined(separator: "; "))")
}
