import AppKit
import UsageCore

/// The key watch's press wait (spec 4.8 닫기): a press under way as a window
/// resigns is taken at that moment, and the judgement runs `PanelPress.grace`
/// after the last button comes up. Stand-ins as in `checkKeyLossAroundPress`: the resign is posted
/// here, the button state comes only through `facts`, and `released()` is
/// called where the session tap would see a mouse-up. Real hardware presses,
/// the order AppKit posts in and which thread it posts on are not shown here.
@MainActor
func checkKeyLossPressWait() {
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
    func reset(screen: PanelScreen = .usage, pressed: Bool = false) {
        now = PanelKeyLoss.Facts(panelOpen: true, panelIsKey: false, keyInApp: false, heldOpen: false, screen: screen, mousePressed: pressed)
    }
    func resign() { center.post(name: NSWindow.didResignKeyNotification, object: window) }

    var want = 0

    // Two buttons down as the keys leave: the first to come up starts nothing.
    reset(pressed: true)
    resign()
    spin()
    watch.released()
    spin(0.2)
    now.mousePressed = false
    watch.released()
    spin(PanelPress.grace * 0.75)
    expect("two buttons, last released, inside the grace", closes: want)
    spin(PanelPress.grace)
    want += 1
    expect("two buttons, last released, grace over", closes: want)

    // A resign posted on the main thread takes the press inside the
    // notification: released before the next turn, with no mouse-up seen.
    reset(pressed: true)
    resign()
    now.mousePressed = false
    spin(PanelPress.grace / 2)
    expect("main-thread resign, released before the judgement, inside the grace", closes: want)
    spin(PanelPress.grace)
    want += 1
    expect("main-thread resign, released before the judgement, grace over", closes: want)

    // A resign posted on another thread is judged on the main thread.
    reset(pressed: true)
    var postedOff = false
    let posted = DispatchSemaphore(value: 0)
    let note = Notification(name: NSWindow.didResignKeyNotification, object: nil)
    nonisolated(unsafe) let offCenter = center
    DispatchQueue.global().async {
        offCenter.post(note)
        posted.signal()
    }
    while posted.wait(timeout: .now()) == .timedOut { spin(0.01) }
    postedOff = true
    spin()
    expect("other-thread resign, held", closes: want)
    now.mousePressed = false
    spin(PanelPress.grace / 2)
    expect("other-thread resign, released, inside the grace", closes: want)
    spin(PanelPress.grace)
    want += 1
    expect("other-thread resign, released, grace over", closes: want)
    if !postedOff { measureFailures.append("key watch: other-thread resign never posted") }

    if watch.isWaiting { measureFailures.append("key watch: a timer left running after the press waits") }
    print("KEY_LOSS_PRESS_WAIT \(steps.joined(separator: "; "))")
}
