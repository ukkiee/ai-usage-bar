import AppKit
import UsageCore

/// The Usage Panel losing the keys: it closes when they left
/// the app, and stays for the app's other windows, the folder picker and a
/// login screen. A window this tool never shows cannot become key, so the
/// watch is driven by posting the resign notification itself.
@MainActor
func checkKeyLoss() {
    func facts(open: Bool = true, key: Bool = false, inApp: Bool = false, held: Bool = false,
               screen: PanelScreen = .usage, pressed: Bool = false) -> PanelKeyLoss.Facts {
        PanelKeyLoss.Facts(panelOpen: open, panelIsKey: key, keyInApp: inApp, heldOpen: held, screen: screen, mousePressed: pressed)
    }
    let table: [(String, PanelKeyLoss.Facts, PanelKeyLoss)] = [
        ("keys left the app", facts(), .close),
        ("keys left the app on settings", facts(screen: .settings), .close),
        ("keys left the app on an account", facts(screen: .account("a")), .close),
        ("keys in another window of the app", facts(inApp: true), .keepOpen),
        ("folder picker up", facts(held: true), .keepOpen),
        ("new account login screen", facts(screen: .newAccountLogin), .keepOpen),
        ("relogin screen", facts(screen: .relogin("a")), .keepOpen),
        ("mouse held down", facts(pressed: true), .afterPress),
        ("panel key again", facts(key: true), .none),
        ("panel closed or closing", facts(open: false), .none),
        ("panel closed, keys elsewhere", facts(open: false, inApp: true, pressed: true), .none),
    ]
    for (label, input, want) in table {
        let got = PanelKeyLoss.outcome(input)
        if got != want { measureFailures.append("key loss \(label): \(got), want \(want)") }
    }

    let center = NotificationCenter()
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
    var now = facts()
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

    resign()
    expect("judged on the next turn, not inside the notification", closes: 0)
    spin()
    expect("keys left the app", closes: 1)
    resign()
    spin()
    expect("second resign of a closed panel", closes: 1)

    now = facts()
    resign()
    // The window that takes the keys becomes key after the old one resigns.
    now.keyInApp = true
    spin()
    expect("keys went to another window of the app", closes: 1)

    now = facts(screen: .newAccountLogin)
    resign()
    spin()
    expect("login screen", closes: 1)

    now = facts(pressed: true)
    resign()
    spin()
    expect("resign during a press waits", closes: 1)
    now.mousePressed = false
    watch.released()
    spin(PanelPress.grace / 2)
    expect("press released, item action still due", closes: 1)
    spin(PanelPress.grace)
    expect("press released, nothing closed it", closes: 2)

    now = facts(pressed: true)
    resign()
    spin()
    watch.released()
    // The item's own action closed the panel on the press's mouse-up.
    now = facts(open: false)
    spin(PanelPress.grace * 1.5)
    expect("item action closed it first", closes: 2)
    watch.released()
    spin(PanelPress.grace * 1.5)
    expect("a later release with nothing waiting", closes: 2)

    watch.stop()
    now = facts()
    resign()
    spin()
    expect("stopped", closes: 2)
    print("KEY_LOSS \(steps.joined(separator: "; "))")
}

/// The key watch around a mouse press. A window this tool never shows cannot
/// become key and no real mouse is pressed here, so the resign notification and
/// the button state are stand-ins: the watch reads the button state only
/// through `facts`, as the app reads `NSEvent.pressedMouseButtons` there.
/// Whether a real resign arrives while the hardware button is still down is not
/// shown here.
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

/// The key watch's press wait: a press under way as a window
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
