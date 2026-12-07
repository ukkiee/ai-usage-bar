import AppKit
import UsageCore

/// The Usage Panel losing the keys (spec 4.8 닫기): it closes when they left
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
