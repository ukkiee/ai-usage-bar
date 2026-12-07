import AppKit
import UsageCore

/// A login ending while the key watch still has to judge a resign that came
/// on the login screen (spec 4.8 닫기): the login screen's exception is the
/// screen the keys moved on, so the late judgement keeps the panel open,
/// while a resign after the login ended closes it. Stand-ins as in
/// `checkKeyLossPressWait`: the resign is posted here and the screen and
/// button state come only through `facts`.
@MainActor
func checkLoginEndKeepsOpen() {
    let center = NotificationCenter()
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
    var now = PanelKeyLoss.Facts(panelOpen: true, panelIsKey: false, keyInApp: false, heldOpen: false, screen: .newAccountLogin, mousePressed: false)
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
        if closes != want { measureFailures.append("login end keeps open \(label): \(closes) closes, want \(want)") }
    }
    func reset(screen: PanelScreen, pressed: Bool = false) {
        closes = 0
        now = PanelKeyLoss.Facts(panelOpen: true, panelIsKey: false, keyInApp: false, heldOpen: false, screen: screen, mousePressed: pressed)
    }
    func resign() { center.post(name: NSWindow.didResignKeyNotification, object: window) }

    // The judgement waits for the next turn; the login ends before it.
    reset(screen: .newAccountLogin)
    resign()
    now.screen = .settings
    spin(PanelPress.grace + 0.1)
    expect("next turn, login ended before the judgement", closes: 0)

    // A press under way: the judgement waits for the release and the grace;
    // the login ends inside the grace.
    reset(screen: .relogin("a"), pressed: true)
    resign()
    spin()
    now.mousePressed = false
    watch.released()
    spin(PanelPress.grace / 2)
    now.screen = .account("a")
    spin(PanelPress.grace)
    expect("grace, login ended inside it", closes: 0)

    // The login ended first: a resign after it closes.
    reset(screen: .settings)
    resign()
    spin(PanelPress.grace + 0.1)
    expect("resign after the login ended", closes: 1)

    // A resign on the login screen still waiting, then a new one after the
    // login ended: the new one is judged and closes.
    reset(screen: .newAccountLogin)
    resign()
    now.screen = .settings
    resign()
    spin(PanelPress.grace + 0.1)
    expect("resign on the login screen, then one after its end", closes: 1)

    // Same press wait, the resign after the login ended.
    reset(screen: .settings, pressed: true)
    resign()
    spin()
    now.mousePressed = false
    watch.released()
    spin(PanelPress.grace + 0.1)
    expect("grace, resign after the login ended", closes: 1)

    if watch.isWaiting { measureFailures.append("login end keeps open: a timer left running") }
    print("LOGIN_END_KEEPS_OPEN \(steps.joined(separator: "; "))")
}

/// A window that plays key status and counts the calls that would put it on
/// screen, make it key or take it off, making none of them: this tool must
/// never take the user's keys. "Key" is this stand-in's flag, not the
/// window server's; real AppKit giving the keys back is not shown here.
private final class KeyHoldingWindow: NSWindow {
    var holdsKeys = false
    var calls: [String] = []
    override var isKeyWindow: Bool { holdsKeys }
    override func makeKey() {
        calls.append("key")
        holdsKeys = true
    }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        calls.append("key")
        calls.append("front")
        holdsKeys = true
    }
    override func orderFront(_ sender: Any?) { calls.append("front") }
    override func orderFrontRegardless() { calls.append("front") }
    override func orderOut(_ sender: Any?) {
        calls.append("out")
        holdsKeys = false
    }
}

/// A login's end opening a panel that still holds the keys (spec 4.10): the
/// panel was closing, its fade not yet over, so it is still the key window.
/// The opening puts it up without them, and the key watch does not take the
/// keys it gave up for keys leaving the panel opened now. And a login end
/// with the item's place unread opens nothing.
@MainActor
func checkLoginEndDropsKeys() {
    var steps: [String] = []
    func fail(_ text: String) { measureFailures.append("login end drops keys: \(text)") }
    let frame = NSRect(x: 0, y: 0, width: 380, height: 200)

    for (label, takesKeys, heldKeys, want, wantKey) in [
        ("key, opened without keys", false, true, ["out", "front"], false),
        ("not key, opened without keys", false, false, ["front"], false),
        ("key, opened from the item", true, true, ["key", "front"], true),
    ] {
        let window = KeyHoldingWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.holdsKeys = heldKeys
        PanelMotion.open(window, to: frame, reduceMotion: true, takesKeys: takesKeys) {}
        steps.append("\(label) \(window.calls) key \(window.isKeyWindow)")
        if window.calls != want { fail("\(label): calls \(window.calls), want \(want)") }
        if window.isKeyWindow != wantKey { fail("\(label): key \(window.isKeyWindow), want \(wantKey)") }
    }

    // The resign of the keys given up comes after the new watch started.
    let center = NotificationCenter()
    let panel = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
    let other = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
    var now = PanelKeyLoss.Facts(panelOpen: true, panelIsKey: false, keyInApp: false, heldOpen: false, screen: .settings, mousePressed: false)
    var closes = 0
    let watch = PanelKeyWatch(center: center, facts: { now }, onClose: {
        closes += 1
        now.panelOpen = false
    })
    defer { watch.stop() }
    func spin() { RunLoop.current.run(until: Date().addingTimeInterval(PanelPress.grace + 0.1)) }
    func expect(_ label: String, closes want: Int) {
        steps.append("\(label) \(closes)")
        if closes != want { fail("\(label): \(closes) closes, want \(want)") }
        closes = 0
        now.panelOpen = true
    }
    watch.skipsResign(of: panel)
    center.post(name: NSWindow.didResignKeyNotification, object: panel)
    spin()
    expect("the panel's dropped keys resign", closes: 0)
    center.post(name: NSWindow.didResignKeyNotification, object: other)
    spin()
    expect("another window resigns meanwhile", closes: 1)
    // A click made the panel key; its next resign is the keys leaving it.
    center.post(name: NSWindow.didBecomeKeyNotification, object: panel)
    center.post(name: NSWindow.didResignKeyNotification, object: panel)
    spin()
    expect("the panel resigns after it was key again", closes: 1)

    // No place under the item: no opening, so no earlier screen is shown.
    var login = PanelNavigation()
    login.openSettings()
    login.show(.addAccount)
    login.show(.newAccountName(.claude))
    login.loginStarted(.newAccount)
    for end in [PanelLoginEnd.loggedIn, .failed] {
        let unplaced = end.opening(.newAccount, from: login, panelOpen: false, itemPlaced: false)
        let placed = end.opening(.newAccount, from: login, panelOpen: false, itemPlaced: true)
        steps.append("\(end) unplaced \(unplaced == nil ? "none" : "opens") placed \(placed == nil ? "none" : "opens")")
        if unplaced != nil { fail("\(end): opened with the item's place unread") }
        if placed == nil { fail("\(end): did not open with the item's place read") }
    }

    print("LOGIN_END_DROPS_KEYS \(steps.joined(separator: "; "))")
}
