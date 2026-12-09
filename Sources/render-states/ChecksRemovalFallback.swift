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

/// "로그아웃 없이 제거" on the failed card, held to 4.5:1 as the card's other
/// button labels are. Measured in the pictures `render-states` saves for that
/// card (the flat stand-in and the pre-26 material, dark and light): inside the
/// button, the fill is the colour most pixels have and the label is the pixel
/// furthest from it. Anti-aliased edges only lower the label's contrast, so a
/// label fainter than 4.5:1 as drawn cannot pass.
///
/// The button is found by drawing the card once more with removal not allowed
/// (`SettingsActions.mayRemove`), which dims the buttons it guards and moves
/// nothing: the widest band of rows that changed is "로그아웃 없이 제거", the
/// one full-width button among them. Not covered: the real glass behind the
/// panel, which cannot be drawn offscreen; the stand-in and the material stand
/// for it.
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
    func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
    func pixels(_ bitmap: NSBitmapImageRep) -> (width: Int, height: Int, data: [[UInt8]]) {
        let bytes = bitmap.bitsPerPixel / 8
        var rows: [[UInt8]] = []
        guard let base = bitmap.bitmapData else { return (0, 0, []) }
        for y in 0..<bitmap.pixelsHigh {
            rows.append(Array(UnsafeBufferPointer(start: base + y * bitmap.bytesPerRow, count: bitmap.pixelsWide * bytes)))
        }
        return (bitmap.pixelsWide, bitmap.pixelsHigh, rows)
    }
    var dimmed = SettingsActions()
    dimmed.mayRemove = { _ in false }
    for slug in ["account-remove-sign-out-failed", "account-remove-sign-out-failed-material"] {
        guard let state = RenderState.all.first(where: { $0.slug == slug }) else {
            measureFailures.append("remove-without-sign-out label: no \(slug) state")
            continue
        }
        for (scheme, name) in [(ColorScheme.dark, "dark"), (.light, "light")] {
            guard let shownView = windowPicture(state, scheme), let dimmedView = windowPicture(state, scheme, actions: dimmed),
                  let other = try? drawWindow(dimmedView, scheme, { _, bitmap in pixels(bitmap) }) else { continue }
            let measured: (ratio: Double, fill: String, text: String)? = try? drawWindow(shownView, scheme) { _, bitmap in
                let shown = pixels(bitmap)
                guard shown.width == other.width, shown.height == other.height, shown.height > 0 else { return nil }
                let bytes = bitmap.bitsPerPixel / 8
                // Bands of rows where the dimmed drawing differs, each with the columns that changed.
                var bands: [(top: Int, bottom: Int, left: Int, right: Int)] = []
                for y in 0..<shown.height {
                    var left = Int.max, right = -1
                    for x in 0..<shown.width where shown.data[y][x * bytes ..< (x + 1) * bytes] != other.data[y][x * bytes ..< (x + 1) * bytes] {
                        left = min(left, x)
                        right = max(right, x)
                    }
                    guard right >= 0 else { continue }
                    if let last = bands.last, last.bottom == y - 1 {
                        bands[bands.count - 1] = (last.top, y, min(last.left, left), max(last.right, right))
                    } else {
                        bands.append((y, y, left, right))
                    }
                }
                guard let button = bands.max(by: { $0.right - $0.left < $1.right - $1.left }) else { return nil }
                // Off the rounded corners and the edge pixels the fill shares with the card.
                let inset = Int(bitmap.size.width > 0 ? 4 * CGFloat(shown.width) / bitmap.size.width : 8)
                var counts: [Int: Int] = [:]
                var colors: [Int: NSColor] = [:]
                for y in (button.top + inset)..<max(button.top + inset, button.bottom - inset) {
                    for x in (button.left + inset)..<max(button.left + inset, button.right - inset) {
                        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        let key = Int((c.redComponent * 255).rounded()) << 16 | Int((c.greenComponent * 255).rounded()) << 8 | Int((c.blueComponent * 255).rounded())
                        counts[key, default: 0] += 1
                        colors[key] = c
                    }
                }
                guard let fillKey = counts.max(by: { $0.value < $1.value })?.key, let fill = colors[fillKey] else { return nil }
                let back = luminance(fill)
                let ranked = colors.mapValues { contrast(luminance($0), back) }
                guard let text = ranked.max(by: { $0.value < $1.value }) else { return nil }
                return (text.value, String(format: "%06x", fillKey), String(format: "%06x", text.key))
            } ?? nil
            guard let measured else {
                measureFailures.append("remove-without-sign-out label \(slug) \(name): the button was not found in the picture")
                continue
            }
            print("REMOVE_WITHOUT_SIGN_OUT_LABEL \(slug) \(name) #\(measured.text) on #\(measured.fill) \(String(format: "%.2f", measured.ratio))")
            if !(measured.ratio >= 4.5) {
                measureFailures.append("remove-without-sign-out label \(slug) \(name): #\(measured.text) on #\(measured.fill) \(measured.ratio):1")
            }
        }
    }
}
