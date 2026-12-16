import AppKit
import UsageCore
import UsageAdapters

// Before anything is drawn: every on-screen string reads it.
AppLanguage.useAtLaunch(.from(preferredLanguages: Locale.preferredLanguages))

// The copy launched first keeps its Menu-Bar Item; any other leaves before making one.
let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map {
    SecondLaunch.RunningApp(bundleIdentifier: $0.bundleIdentifier, processIdentifier: $0.processIdentifier, launchDate: $0.launchDate)
}
if SecondLaunch.shouldQuit(
    bundleIdentifier: Bundle.main.bundleIdentifier,
    processIdentifier: ProcessInfo.processInfo.processIdentifier,
    launchDate: NSRunningApplication.current.launchDate,
    running: running,
    replaced: SecondLaunch.replacedProcess(in: CommandLine.arguments)
) {
    exit(0)
}

let environment = Environment.live()
// Two copies may each miss the other in the list above. The state folder's
// lock decides between them: a global, so it is held until the process ends.
let stateFolder = SecondLaunch.holdStateFolder(environment)
if stateFolder.endsThisCopy {
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate(environment: environment, renewsLogins: stateFolder.renewsLogins)
app.delegate = delegate
// A menu-bar-only app: no Dock icon, no main window (LSUIElement in the bundle).
app.setActivationPolicy(.accessory)
app.run()
