import AppKit
import SwiftUI
import UsageCore

/// A borderless window that counts as key, so a field in it takes typing
/// and Return the way the panel's does.
private final class CheckKeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

@MainActor
private func allSubviews(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(allSubviews)
}

@MainActor
private func settle() {
    RunLoop.current.run(until: Date().addingTimeInterval(0.04))
}

/// A Claude login screen whose code field is being edited, then a refused
/// paste adds a line that takes it past the panel's cap: the field must stay
/// the same one, keep the focus, take the next letter, and send the code on
/// Return without opening the browser. A new Account and "다시 로그인" both.
@MainActor
func checkLoginCodeFieldAcrossCap() {
    for title in [nil, "claude-work 다시 로그인"] {
        let label = title == nil ? "new" : "relogin"
        var typed: [String] = []
        var sent = 0
        var opened = 0
        let actions = LoginActions(setCode: { typed.append($0) }, sendCode: { sent += 1 }, openBrowser: { opened += 1 })
        let sheet = AddAccountSheet(provider: .claude, name: "claude-2", folderText: "~/.claude-2", hint: "", problem: nil, canLogIn: true, phase: .running)
        func screen(refused: Bool) -> LoginScreen {
            var screen = LoginScreen(provider: .claude, title: title)
            screen.progress = LoginProgress(link: "https://a.example/x")
            if refused { screen.codeRefusal = LoginScreen.codeNotOneLine }
            return screen
        }
        let plain = LoginView(screen: screen(refused: false), sheet: sheet, actions: actions)
        let refused = LoginView(screen: screen(refused: true), sheet: sheet, actions: actions)
        let low = LoginView.fitted(plain, maxHeight: .greatestFiniteMagnitude).height
        let high = LoginView.fitted(refused, maxHeight: .greatestFiniteMagnitude).height
        guard high > low + 2 else { return measureFailures.append("login code \(label): refusal adds no height (\(low) -> \(high))") }
        // Inside the cap before the refusal, past it after.
        let cap = ((low + high) / 2).rounded()
        let before = LoginView.fitted(plain, maxHeight: cap)
        let after = LoginView.fitted(refused, maxHeight: cap)
        guard before.view.contentMaxHeight == nil, after.view.contentMaxHeight != nil else {
            return measureFailures.append("login code \(label): cap \(cap) does not cross the scrolling branch")
        }
        let hosting = NSHostingView(rootView: before.view)
        let window = CheckKeyWindow(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: before.height), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.contentView = nil }
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: before.height)
        hosting.layoutSubtreeIfNeeded()
        guard let field = allSubviews(hosting).lazy.compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }),
              window.makeFirstResponder(field) else {
            return measureFailures.append("login code \(label): no code field to focus")
        }
        settle()
        hosting.rootView = after.view
        window.setContentSize(NSSize(width: PanelView.width, height: after.height))
        hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: after.height)
        hosting.layoutSubtreeIfNeeded()
        settle()
        let same = allSubviews(hosting).contains { $0 === field }
        let editing = field.currentEditor() != nil
        func key(_ letter: String, _ code: UInt16) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                               context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code) else { return }
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
            settle()
        }
        key("k", 40)
        key("\r", 36)
        print("LOGIN_CODE \(label) cap \(cap) full \(low)->\(high) sameField \(same) editing \(editing) typed \(typed) sent \(sent) browser \(opened)")
        // The field also hands back the unchanged empty code as it settles.
        if !same || !editing || typed.filter({ !$0.isEmpty }) != ["k"] || sent != 1 || opened != 0 {
            measureFailures.append("login code \(label) at \(cap)pt: sameField \(same) editing \(editing) typed \(typed) sent \(sent) browser \(opened)")
        }
    }
}

/// "제거" on the grey button of the "계정 제거" card: 4.5:1 or more against
/// the greys measured under it in the flat and stand-in material pictures
/// (dark #434244 and #3b3b3b, light #cfcecf and #d7d7d7), and still a red.
@MainActor
func checkDestructiveLabel() {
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
    for (scheme, backs) in [(ColorScheme.dark, [0x434244, 0x3B3B3B]), (.light, [0xCFCECF, 0xD7D7D7])] {
        let label = SheetButtonStyle.destructiveLabel(scheme)
        for back in backs {
            let (x, y) = (luminance(label), luminance(grey(back)))
            let ratio = (max(x, y) + 0.05) / (min(x, y) + 0.05)
            print("REMOVE_LABEL \(scheme) on \(String(back, radix: 16)) \(String(format: "%.2f", ratio))")
            if !(ratio >= 4.5) { measureFailures.append("remove label \(scheme) on #\(String(back, radix: 16)): \(ratio):1") }
        }
        if let c = label.usingColorSpace(.sRGB), !(c.redComponent > c.greenComponent + 0.3 && c.redComponent > c.blueComponent + 0.3) {
            measureFailures.append("remove label \(scheme) is not a red")
        }
    }
}

/// A waiting login screen and a name screen waiting for an earlier login, as
/// `PanelMeasure` lays them out: no spinner (so none starts) and the same
/// height as the copy on screen, which does show one.
@MainActor
func checkMeasuringSpinner() {
    var screen = LoginScreen(provider: .claude)
    screen.progress = LoginProgress(link: "https://a.example/x")
    let running = AddAccountSheet(provider: .claude, name: "claude-2", folderText: "~/.claude-2", hint: "", problem: nil, canLogIn: true, phase: .running)
    var waiting = AddAccountSheet(provider: .claude, name: "claude-2", folderText: "~/.claude-2", hint: "", problem: nil, canLogIn: true)
    waiting.waitsForEarlierFlow = true
    let views: [(String, AnyView)] = [
        ("login", AnyView(LoginView(screen: screen, sheet: running))),
        ("name", AnyView(AddAccountNameView(sheet: waiting))),
    ]
    for (label, view) in views {
        func laidOut(measuring: Bool) -> (spinners: Int, height: CGFloat) {
            let hosting = NSHostingView(rootView: view.environment(\.panelMeasuring, measuring))
            let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            defer { window.contentView = nil }
            window.contentView = hosting
            hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let height = hosting.fittingSize.height
            hosting.frame = NSRect(origin: .zero, size: CGSize(width: PanelView.width, height: height))
            hosting.layoutSubtreeIfNeeded()
            return (allSubviews(hosting).filter { $0 is NSProgressIndicator }.count, height)
        }
        let measured = laidOut(measuring: true)
        let shown = laidOut(measuring: false)
        let fitted = PanelMeasure.height(of: view)
        print("SPINNER \(label) measuring \(measured.spinners) shown \(shown.spinners) heights \(measured.height) \(shown.height) measure \(fitted)")
        if measured.spinners != 0 || shown.spinners == 0 || abs(measured.height - shown.height) > 0.01 || abs(fitted - shown.height) > 0.01 {
            measureFailures.append("\(label) spinner: measuring \(measured.spinners), shown \(shown.spinners), heights \(measured.height) / \(shown.height) / \(fitted)")
        }
    }
}
