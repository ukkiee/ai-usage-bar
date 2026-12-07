import ServiceManagement
import UsageCore

/// The app's own entry in System Settings > Login Items.
struct SystemLoginItem: LoginItem {
    /// "Requires approval" counts as off: the app does not start at login until
    /// the user allows it in System Settings.
    var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    func setEnabled(_ on: Bool) throws {
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
