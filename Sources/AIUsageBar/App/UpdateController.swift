import AppKit
import UsageCore

/// The update line's buttons, the daily check and "Check Now", for the running app. The
/// rules live in `UpdateKeeper`; this keeps `AppState.updates` and does
/// what only the app can: its bundle path, its pid, opening a page, quitting.
@MainActor
final class UpdateController {
    private let keeper: UpdateKeeper
    private let state: AppState
    /// Work a relaunch would cut short, asked at the press and before quitting.
    private let busy: () -> UpdateBusy?
    private var installing = false

    init(environment: UsageCore.Environment, state: AppState, busy: @escaping () -> UpdateBusy?) {
        keeper = UpdateKeeper(environment: environment, current: Self.currentVersion)
        self.state = state
        self.busy = busy
    }

    /// CFBundleShortVersionString; nil for a run outside a bundle.
    static var currentVersion: ReleaseVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(ReleaseVersion.init(bundleVersion:))
    }

    /// Once at launch, before the first check: whether the last run's install took.
    func launched() async {
        if case .notInstalled(let version) = await keeper.launched() {
            state.updates.problem = .notInstalled(version)
        }
        await showNotice()
    }

    /// From the refresh rounds; the keeper decides whether it is due.
    func checkIfDue() async {
        if case .ran = await keeper.checkIfDue() { await showNotice() }
    }

    /// "Check Now" in the settings. Its line says what it found; a newer
    /// version comes up as the notice, which the version line then draws.
    func checkNow() {
        guard state.updates.byHand != .checking else { return }
        state.updates.byHand = .checking
        Task {
            let run = await keeper.checkNow()
            // The notice first: a newer version found would otherwise leave
            // the line blank until it lands.
            await showNotice()
            state.updates.byHand = UpdateCheckByHand(run)
        }
    }

    private func showNotice() async {
        state.updates.notice = await keeper.notice()
    }

    func press(_ press: PanelUpdateLine.Press) {
        switch press {
        case .skip(let version):
            state.updates.problem = nil
            Task {
                await keeper.skip(version)
                await showNotice()
            }
        case .openPage(let page):
            state.updates.problem = nil
            NSWorkspace.shared.open(page)
        case .install:
            Task { await install() }
        }
    }

    private func install() async {
        guard !installing, let release = state.updates.notice, let package = release.package else { return }
        if let busy = busy() {
            state.updates.problem = .busy(busy)
            return
        }
        installing = true
        defer { installing = false }
        state.updates.problem = nil
        let version = release.version
        state.updates.progress = UpdateProgress(version: version, stage: .downloading)
        let prepared = await keeper.prepare(release, package: package, bundlePath: Bundle.main.bundlePath) { stage in
            await MainActor.run { [weak self] in self?.state.updates.progress = UpdateProgress(version: version, stage: stage) }
        }
        let update: PreparedUpdate
        switch prepared {
        case .success(let staged): update = staged
        case .failure(let failure): return stop(.stopped(failure))
        }
        state.updates.progress = UpdateProgress(version: version, stage: .restarting)
        await waitForRefresh()
        // A login or removal may have started during the download.
        if let busy = busy() {
            await keeper.discard(update)
            return stop(.busy(busy))
        }
        if case .failure(let failure) = await keeper.handOver(update, waitingFor: ProcessInfo.processInfo.processIdentifier) {
            return stop(.stopped(failure))
        }
        NSApp.terminate(nil)
    }

    private func stop(_ problem: UpdateProblem) {
        state.updates.progress = nil
        state.updates.problem = problem
    }

    /// A refresh may be running Claude Code for a Delegated Refresh; quitting
    /// would end it halfway. Bounded, as the Quit button does not wait at all.
    private func waitForRefresh() async {
        let deadline = ContinuousClock.now + UpdateBusy.refreshWait
        while state.snapshot.isRefreshing, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}
