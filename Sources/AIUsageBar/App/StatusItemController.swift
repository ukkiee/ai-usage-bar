import AppKit
import Observation
import UsageCore

/// Draws the Menu-Bar Item from `MenuBarModel`. It computes nothing itself.
@MainActor
final class StatusItemController: NSObject {
    private let state: AppState
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var minuteTimer: Timer?
    /// What the button shows now: an observed change that leaves both alike
    /// (an install's next stage, say) draws nothing.
    private var drawn: (model: MenuBarModel, label: String)?
    /// Either mouse button: both open and close the Usage Panel.
    var onClick: ((NSStatusBarButton) -> Void)?

    init(state: AppState) {
        self.state = state
        super.init()
        item.button?.target = self
        item.button?.action = #selector(clicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageOnly
        render()
        observe()
        // Staleness depends on the clock as well as the snapshot, so redraw each minute.
        minuteTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        onClick?(sender)
    }

    private func observe() {
        withObservationTracking {
            _ = state.snapshot
            _ = state.settings
            _ = state.updates
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.render()
                self?.observe()
            }
        }
    }

    private func render() {
        guard let button = item.button else { return }
        let now = Date()
        let shown = state.settings.display.usageShown
        let model = MenuBarModel(snapshot: state.snapshot, now: now, usageShown: shown, updates: state.updates)
        let label = MenuBarAccessibility.label(snapshot: state.snapshot, now: now, usageShown: shown, updates: state.updates)
        if let drawn, drawn.model == model, drawn.label == label { return }
        drawn = (model, label)
        button.setAccessibilityLabel(label)
        button.image = model.showsAppIcon ? MenuBarTitle.appIcon(update: model.showsUpdateBadge) : MenuBarTitle.make(model)
    }
}
