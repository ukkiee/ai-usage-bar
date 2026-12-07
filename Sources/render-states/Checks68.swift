import AppKit
import UsageCore

/// The key watch around a mouse press (spec 4.8 닫기). A window this tool
/// never shows cannot become key and no real mouse is pressed here, so the resign notification and the button state are
/// stand-ins: the watch reads the button state only through `facts`, as the
/// app reads `NSEvent.pressedMouseButtons` there. Whether a real resign
/// arrives while the hardware button is still down is not shown here.
@MainActor
func checkKeyLossAroundPress() {
    let center = NotificationCenter()
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
    var now = PanelKeyLoss.Facts(panelOpen: true, panelIsKey: false, keyInApp: false, heldOpen: false, screen: .usage, mousePressed: false)
    var closes = 0
    let watch = PanelKeyWatch(center: center, facts: { now }, onClose: {
        closes += 1
        now.panelOpen = false
    })
    defer { watch.stop() }
    func spin(_ seconds: Double = 0.05) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    var steps: [String] = []
    func expect(_ label: String, closes want: Int) {
        steps.append("\(label) \(closes)")
        if closes != want { measureFailures.append("key watch \(label): \(closes) closes, want \(want)") }
    }
    func resign() { center.post(name: NSWindow.didResignKeyNotification, object: window) }
    func reset(screen: PanelScreen = .usage, pressed: Bool = false) {
        now = PanelKeyLoss.Facts(panelOpen: true, panelIsKey: false, keyInApp: false, heldOpen: false, screen: screen, mousePressed: pressed)
    }

    // The release comes before the turn the resign is judged on.
    reset(pressed: true)
    resign()
    now.mousePressed = false
    watch.released()
    spin()
    expect("released before the first judgement, inside the grace", closes: 0)
    spin(PanelPress.grace)
    expect("released before the first judgement, grace over", closes: 1)

    // Another resign while the released press still has its grace.
    reset(pressed: true)
    resign()
    spin()
    now.mousePressed = false
    watch.released()
    spin(PanelPress.grace / 4)
    resign()
    spin()
    expect("second resign inside the grace", closes: 1)
    spin(PanelPress.grace)
    expect("second resign, grace over", closes: 2)

    // No mouse-up ever arrives (no session tap): the button state alone shows the release.
    reset(pressed: true)
    resign()
    spin()
    expect("held without a tap", closes: 2)
    now.mousePressed = false
    spin(PanelPress.grace / 2)
    expect("released without a tap, inside the grace", closes: 2)
    spin(PanelPress.grace)
    expect("released without a tap, grace over", closes: 3)
    if watch.isWaiting { measureFailures.append("key watch: still waiting on a press after closing") }

    if watch.isWaiting { measureFailures.append("key watch: a timer left running") }
    print("KEY_LOSS_PRESS \(steps.joined(separator: "; "))")
}
