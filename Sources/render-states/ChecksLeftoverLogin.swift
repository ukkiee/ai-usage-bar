import AppKit
import SwiftUI
import UsageCore

/// Stands in for `UsagePanel` (app target, not built here) as a key panel.
private final class ClearingSheetPanelStandIn: NSPanel {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

@MainActor
private func clearingSheetTree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(clearingSheetTree)
}

/// The name screen while a login left at the path is signed out ("이전 로그인을
/// 정리하는 중…", app-login spec 4.8): Return and keypad Enter press nothing,
/// the name field is off and the spinner shows. The same keys on the same
/// screen before the press reach "계속" once each, so a key that never got to
/// the button does not pass for one the screen kept from it. Judged by how
/// many times "계속"'s action ran, never by which key monitor saw a key.
@MainActor
func checkClearingSheetKeys() {
    _ = NSApplication.shared
    func run(_ phase: AddAccountSheet.Phase) -> (presses: Int, nameOn: Bool?, spinners: Int) {
        var presses = 0
        var actions = AddAccountActions()
        actions.logIn = { presses += 1 }
        let hosting = NSHostingView(rootView: AddAccountNameView(sheet: Fixed.addSheet(name: "2", phase: phase), actions: actions, logo: { _ in nil }))
        let panel = ClearingSheetPanelStandIn(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 500), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.contentView = nil }
        panel.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: 500)
        func settle(_ seconds: Double = 0.06) {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
            hosting.layoutSubtreeIfNeeded()
        }
        settle()
        for (letter, code) in [("\r", UInt16(36)), ("\u{3}", UInt16(76))] {
            guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                              context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code) else { continue }
            if !panel.performKeyEquivalent(with: down) { panel.sendEvent(down) }
            settle(0.2)
        }
        let tree = clearingSheetTree(hosting)
        let name = tree.lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable }
        return (presses, name?.isEnabled, tree.filter { $0 is NSProgressIndicator }.count)
    }
    let editing = run(.editing)
    let clearing = run(.clearingLeftoverLogin)
    print("CLEARING_SHEET_KEYS editing presses \(editing.presses) name \(String(describing: editing.nameOn)); clearing presses \(clearing.presses) name \(String(describing: clearing.nameOn)) spinners \(clearing.spinners)")
    if editing.presses != 2 { measureFailures.append("clearing sheet keys: Return and keypad Enter pressed 계속 \(editing.presses) times before the press (want 2)") }
    if clearing.presses != 0 { measureFailures.append("clearing sheet keys: 계속 pressed \(clearing.presses) times while clearing (want 0)") }
    if clearing.nameOn != false { measureFailures.append("clearing sheet keys: name field \(String(describing: clearing.nameOn)) while clearing (want off)") }
    if clearing.spinners == 0 { measureFailures.append("clearing sheet keys: no spinner while clearing") }
}
