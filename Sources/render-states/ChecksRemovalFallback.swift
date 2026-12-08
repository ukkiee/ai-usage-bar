import AppKit
import SwiftUI
import UsageCore

/// Stands in for `UsagePanel` (app target, not built here) as far as Esc
/// goes.
private final class FailedCardPanelStandIn: NSPanel {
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
private func failedCardTree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(failedCardTree)
}

/// The "계정 제거" card after a failed sign-out ("로그아웃하지 못했어요" and
/// "로그아웃 없이 제거", app-login spec 4.5, 6): Return, Esc and keypad Enter
/// each cancel the card as before (the card's cancel runs once, the key
/// reaches no window, Esc leaves the panel open) and none of them presses
/// "로그아웃 없이 제거" or "제거". A key counts as taken as in
/// `checkRemovingCardKeys`: by the card's cancel calls, as local monitors
/// run in no fixed order. Each key gets a card of its own, since the first
/// one closes it.
@MainActor
func checkSignOutFailedCardKeys() {
    _ = NSApplication.shared
    let row = Fixed.settings().accounts[1]
    let confirmation = Fixed.removal(row)
    var lines: [String] = []
    for (name, letter, code) in [("Return", "\r", UInt16(36)), ("Esc", "\u{1b}", UInt16(53)), ("Enter", "\u{3}", UInt16(76))] {
        var writes: [String] = []
        var actions = SettingsActions()
        actions.setName = { _, name in writes.append("name \(name)") }
        actions.setBadge = { _, badge in writes.append("badge \(badge)") }
        actions.setShown = { _, on in writes.append("shown \(on)") }
        actions.setModelLimit = { _, id, on in writes.append("limit \(id) \(on)") }
        actions.relogin = { _ in writes.append("relogin") }
        actions.removalConfirmation = { _ in confirmation }
        actions.remove = { _ in writes.append("remove"); return nil }
        actions.removeWithoutSignOut = { _ in writes.append("removeWithoutSignOut"); return nil }
        let content = AccountScreenView(row: row, actions: actions, confirming: confirmation, removalEnding: .signOutFailed(.exitCode(1)))
        var cancels = 0
        let counted = content.transformPreference(SubscreenOverlay.self) { card in
            guard let shown = card else { return }
            card = SubscreenCard(view: shown.view, cancel: { cancels += 1; shown.cancel() })
        }
        let hosting = NSHostingView(rootView: SubscreenView(title: row.name, content: AnyView(counted)))
        let panel = FailedCardPanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.contentView = nil }
        panel.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: 600)
        func settle(_ seconds: Double = 0.06) {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
            hosting.layoutSubtreeIfNeeded()
        }
        settle()
        func nameField() -> NSTextField? { failedCardTree(hosting).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable } }
        func cardShown() -> Bool { nameField()?.isEnabled == false }
        guard nameField() != nil else { return measureFailures.append("failed card keys: no name field") }
        if !cardShown() { measureFailures.append("failed card keys \(name): the card is not up at the start") }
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
        let line = "\(name): cancels \(cancels) card \(cardShown()) panel Esc \(panel.escapes) toWindow \(reached) writes \(writes)"
        lines.append(line)
        if cancels != 1 || cardShown() || panel.escapes != 0 || reached || !writes.isEmpty {
            measureFailures.append("failed card keys \(line) (want cancels 1, card false, Esc 0, toWindow false, writes [])")
        }
    }
    print("SIGN_OUT_FAILED_CARD_KEYS \(lines.joined(separator: "; "))")
}

/// "로그아웃 없이 제거" is a grey sheet button (`SheetButtonStyle`): its
/// label is the primary text colour on the button's grey over the card, held
/// to 4.5:1 as the card's other button labels are. The greys are those
/// `checkDestructiveLabel` measures the red on.
@MainActor
func checkRemoveWithoutSignOutLabel() {
    func luminance(_ color: NSColor) -> Double {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .nan }
        func linear(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
    func grey(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    for (name, appearance, backs) in [("dark", NSAppearance.Name.darkAqua, [0x434244, 0x3B3B3B]), ("light", .aqua, [0xCFCECF, 0xD7D7D7])] {
        var label = NSColor.labelColor
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            label = NSColor.labelColor.usingColorSpace(.sRGB) ?? NSColor.labelColor
        }
        for back in backs {
            // The label colour carries an alpha: laid over the grey first.
            let over = label.blended(withFraction: 1 - label.alphaComponent, of: grey(back)) ?? label
            let solid = over.withAlphaComponent(1)
            let (x, y) = (luminance(solid), luminance(grey(back)))
            let ratio = (max(x, y) + 0.05) / (min(x, y) + 0.05)
            print("REMOVE_WITHOUT_SIGN_OUT_LABEL \(name) on \(String(back, radix: 16)) \(String(format: "%.2f", ratio))")
            if !(ratio >= 4.5) { measureFailures.append("remove-without-sign-out label \(name) on #\(String(back, radix: 16)): \(ratio):1") }
        }
    }
}
