import AppKit
import UsageCore

/// A window that counts the calls that would put it on screen or make it key
/// and makes none of them: this tool must never take the user's keys.
private final class CountingWindow: NSWindow {
    var keyRequests = 0
    var fronts = 0
    override func makeKey() { keyRequests += 1 }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        keyRequests += 1
        fronts += 1
    }
    override func orderFront(_ sender: Any?) { fronts += 1 }
    override func orderFrontRegardless() { fronts += 1 }
}

/// A login's end and the Usage Panel (spec 4.10, 4.8 닫기): a closed panel
/// opens on the login's result without the keys, an open one stays. The
/// controller's wiring (the flow telling the end, the panel opening from the
/// item) is not run here; the window is a stand-in that never goes on screen,
/// so "no keys" is counted as no key request, not read from a real key window.
@MainActor
func checkLoginEndOpens() {
    var steps: [String] = []
    func fail(_ text: String) { measureFailures.append("login end: \(text)") }

    // Where a closed panel opens for each end.
    var newLogin = PanelNavigation()
    newLogin.openSettings()
    newLogin.show(.addAccount)
    newLogin.show(.newAccountName(.claude))
    newLogin.loginStarted(.newAccount)
    var fromAccount = PanelNavigation()
    fromAccount.openSettings()
    fromAccount.show(.account("a"))
    _ = fromAccount.startLogin(.relogin("a"), running: nil)
    var fromUsage = PanelNavigation()
    _ = fromUsage.startLogin(.relogin("a"), running: nil)
    // The panel was moved off the login screen before it closed.
    var movedOff = fromAccount
    movedOff.openSettings()
    let cases: [(String, PanelLogin, PanelLoginEnd, PanelNavigation, [PanelScreen])] = [
        ("new, logged in", .newAccount, .loggedIn, newLogin, [.usage, .settings]),
        ("new, failed", .newAccount, .failed, newLogin, [.usage, .settings, .newAccountLogin]),
        ("relogin from account, logged in", .relogin("a"), .loggedIn, fromAccount, [.usage, .settings, .account("a")]),
        ("relogin from account, failed", .relogin("a"), .failed, fromAccount, [.usage, .settings, .account("a"), .relogin("a")]),
        ("relogin from usage, logged in", .relogin("a"), .loggedIn, fromUsage, [.usage]),
        ("relogin moved off, failed", .relogin("a"), .failed, movedOff, [.usage, .settings, .account("a"), .relogin("a")]),
    ]
    for (label, login, end, navigation, want) in cases {
        guard let opened = end.opening(login, from: navigation, panelOpen: false, itemPlaced: true) else {
            fail("\(label): a closed panel did not open")
            continue
        }
        steps.append("\(label) \(opened.path)")
        if opened.path != want { fail("\(label): opened on \(opened.path), want \(want)") }
        // After a login the flow tells the panel its screens closed: nothing moves again.
        var told = opened
        if end == .loggedIn { told.loginClosed(login) }
        if told != opened { fail("\(label): the close after the opening moved the panel to \(told.path)") }
        // An open panel is the user's: it neither moves nor closes.
        if end.opening(login, from: navigation, panelOpen: true, itemPlaced: true) != nil { fail("\(label): an open panel was opened again") }
    }

    // The opening asks for no keys; the usual one still does.
    let frame = NSRect(x: 0, y: 0, width: 380, height: 200)
    for takesKeys in [false, true] {
        let window = CountingWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        PanelMotion.open(window, to: frame, reduceMotion: true, takesKeys: takesKeys) {}
        let wantKeys = takesKeys ? 1 : 0
        steps.append("open takesKeys \(takesKeys): keys \(window.keyRequests) fronts \(window.fronts)")
        if window.keyRequests != wantKeys { fail("open takesKeys \(takesKeys): \(window.keyRequests) key requests, want \(wantKeys)") }
        if window.fronts != 1 { fail("open takesKeys \(takesKeys): put in front \(window.fronts) times, want 1") }
    }

    // The key watch of a panel opened without the keys: nothing closes it
    // until a window of the app resigns; a login screen going, with the
    // keys out of the app, closes nothing either.
    let center = NotificationCenter()
    let resigning = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
    var now = PanelKeyLoss.Facts(panelOpen: true, panelIsKey: false, keyInApp: false, heldOpen: false, screen: .settings, mousePressed: false)
    var closes = 0
    let watch = PanelKeyWatch(center: center, facts: { now }, onClose: {
        closes += 1
        now.panelOpen = false
    })
    defer { watch.stop() }
    func spin(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    spin(PanelPress.grace + 0.1)
    steps.append("opened without keys \(closes)")
    if closes != 0 { fail("a panel opened without the keys closed \(closes) times") }
    now = PanelKeyLoss.Facts(panelOpen: true, panelIsKey: false, keyInApp: false, heldOpen: false, screen: .newAccountLogin, mousePressed: false)
    center.post(name: NSWindow.didResignKeyNotification, object: resigning)
    spin(0.05)
    now.screen = .settings
    spin(PanelPress.grace + 0.1)
    steps.append("login screen gone, keys out \(closes)")
    if closes != 0 { fail("an open panel closed \(closes) times as its login screen went") }

    // The item's press memory: a press that closed the panel during the
    // login neither keeps the opening from happening nor keeps the first
    // click on the item after it from closing the panel.
    var press = PanelPress()
    press.closed(by: 41)
    let afterOutside = press.itemAction(press: 42, panelOpen: true)
    press.pressedItem(50)
    press.closed(by: press.columnPress)
    let afterKeys = press.itemAction(press: 51, panelOpen: true)
    steps.append("first item click \(afterOutside) \(afterKeys)")
    if afterOutside != .close || afterKeys != .close { fail("first item click after the opening: \(afterOutside), \(afterKeys), want close") }

    print("LOGIN_END_OPENS \(steps.joined(separator: "; "))")
}
