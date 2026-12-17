import AppKit
import SwiftUI
import UsageCore

/// What the settings screens do when the user acts. The app sends every change
/// through its one settings writer and moves the panel between screens.
struct SettingsActions {
    var setLaunchAtLogin: (Bool) -> Void = { _ in }
    /// "iCloud Sync", after its confirmation when turned on.
    var setMacTotals: (Bool) -> Void = { _ in }
    /// "Check Now" beside the version.
    var checkUpdatesNow: () -> Void = {}
    /// The version line's button while the panel has an update line: the
    /// panel's own `onUpdatePress`, set by `PanelController`.
    var pressUpdate: (PanelUpdateLine.Press) -> Void = { _ in }
    /// "Make New Key": a new key saved, put in (`LoginSyncConsent`) and put
    /// on the clipboard. False when it was not saved.
    var makeLoginSyncKey: () -> Bool = { false }
    /// "Copy Key": false when this Mac's key does not read.
    var copyLoginSyncKey: () -> Bool = { false }
    /// "Use Pasted Key": the key on the clipboard saved and put in.
    var pasteLoginSyncKey: () -> PastedKey = { .notAKey }
    /// "Use This Key": the key file left from before put in. False when it failed.
    var useKeptLoginSyncKey: () -> Bool = { false }
    /// "Remove Key", once confirmed: the key file deleted and the consent
    /// taken back. False when the key file was not removed.
    var removeLoginSyncKey: () -> Bool = { false }
    /// "Receive login from other Macs" of a Codex Account, by id.
    var setReceivesLogin: (String, Bool) -> Void = { _, _ in }
    /// The ids as listed, then the dragged rows and where they were dropped.
    var move: ([String], IndexSet, Int) -> Void = { _, _, _ in }
    var setShown: (String, Bool) -> Void = { _, _ in }
    var setName: (String, String) -> Void = { _, _ in }
    var setBadge: (String, String) -> Void = { _, _ in }
    var setDisplay: (WritableKeyPath<PanelDisplay, Bool>, Bool) -> Void = { _, _ in }
    /// "Show usage as" and "Reset times".
    var setUsageShown: (UsageShown) -> Void = { _ in }
    var setResetTimes: (ResetTimes) -> Void = { _ in }
    /// Account id, window id, on.
    var setModelLimit: (String, String, Bool) -> Void = { _, _, _ in }
    /// A row of the Account list: that Account's screen.
    var openAccount: (String) -> Void = { _ in }
    /// "Add Account": the add-account screen.
    var addAccount: () -> Void = {}
    /// "Sign In Again" of an Account, by id.
    var relogin: (String) -> Void = { _ in }
    /// "Remove Account": what the confirmation of an Account shows, by id.
    var removalConfirmation: (String) -> RemovalConfirmation? = { _ in nil }
    /// False for a Default Account's folder under another name: no button.
    var offersRemoval: (String) -> Bool = { _ in true }
    /// False while a login works in the Account's folder: the button is off.
    var mayRemove: (String) -> Bool = { _ in true }
    /// Takes the Account off (`AccountRemoval.remove`): signs its folder out,
    /// moves it to the Trash and forgets it. How it ended, or nil when it did
    /// not run.
    var remove: (String) async -> RemovalResult? = { _ in nil }
    /// "Remove Without Signing Out" (`AccountRemoval.removeWithoutSignOut`), offered
    /// once a sign-out failed. How it ended, or nil when it did not run.
    var removeWithoutSignOut: (String) async -> RemovalResult? = { _ in nil }
    /// "OK" (or Return, Esc) on the card a removal ended on with the
    /// Account forgotten (`RemovalResult.holdsAccountScreen`): the panel
    /// leaves the Account screen (`PanelNavigation.closeRemovalEnding`).
    var closeRemovalEnding: (String) -> Void = { _ in }
}

/// The settings screen: the Account list, the display menus and
/// switches, and the general lines, drawn from `SettingsModel` alone.
struct SettingsScreenView: View {
    let model: SettingsModel
    /// The logo with its Account Badge, as the menu bar draws it.
    let logo: (Provider, String?) -> NSImage?
    /// What the list says with no row (`SettingsModel.emptyListText`).
    var accountsEmptyText: String? = SettingsModel.noAccounts
    var actions = SettingsActions()
    /// A drag to draw as it stands, for a still picture of the screen.
    var drag: AccountDrag?
    /// The "iCloud Sync" confirmation drawn as up, for a still picture of the screen.
    var macTotalsConfirming = false
    /// The "Remove Key" confirmation drawn as up, for a still picture of the screen.
    var keyRemovalConfirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSection(title: SettingsModel.sectionTitles.accounts) {
                AccountListView(rows: model.accounts, emptyText: accountsEmptyText, logo: logo, actions: actions, drag: drag)
                Divider().opacity(0.5)
                Button(action: actions.addAccount) {
                    Label(SettingsModel.addAccountTitle, systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
            }
            SettingsSection(title: SettingsModel.sectionTitles.display) {
                MenuRow(title: PanelDisplay.usageShownTitle, options: UsageShown.allCases, label: \.menuName, selection: model.display.usageShown, set: actions.setUsageShown)
                MenuRow(title: PanelDisplay.resetTimesTitle, options: ResetTimes.allCases, label: \.label, selection: model.display.resetTimes, set: actions.setResetTimes)
                ForEach(PanelDisplay.items) { item in
                    SwitchRow(title: item.title, isOn: model.display[keyPath: item.keyPath]) { actions.setDisplay(item.keyPath, $0) }
                }
                Text(SettingsModel.displayNote).font(.caption).foregroundStyle(.secondary)
            }
            SettingsSection(title: SettingsModel.sectionTitles.general) {
                SwitchRow(title: model.general.launchAtLoginTitle, isOn: model.general.launchAtLogin, set: actions.setLaunchAtLogin)
                MacTotalsRow(model: model.general.macTotals, set: actions.setMacTotals, confirming: macTotalsConfirming)
                LoginSyncRow(model: model.general.loginSync, actions: actions, confirmingRemoval: keyRemovalConfirming)
                ValueRow(title: model.general.refreshTitle, value: model.general.refreshText)
                if model.general.offersCheckNow {
                    VersionRow(general: model.general, actions: actions)
                } else {
                    ValueRow(title: model.general.versionTitle, value: model.general.versionText)
                }
            }
        }
    }
}

/// A titled group on a faint card, the settings screens' one grouping.
struct SettingsSection<Content: View>: View {
    /// Nil where the screen's own title already names the group.
    let title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PanelFill(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .font(.system(size: 12.5))
    }
}

/// A title and a pop-up menu of its values; the menu carries the title as its name.
private struct MenuRow<Value: Hashable & Identifiable>: View {
    let title: String
    let options: [Value]
    let label: (Value) -> String
    let selection: Value
    let set: (Value) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 8)
            Picker(title, selection: Binding(get: { selection }, set: { set($0) })) {
                ForEach(options) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel(title)
        }
    }
}

/// A title and a switch; the switch carries the title as its name.
struct SwitchRow: View {
    let title: String
    let isOn: Bool
    var name: String?
    let set: (Bool) -> Void

    init(title: String, isOn: Bool, name: String? = nil, set: @escaping (Bool) -> Void) {
        self.title = title
        self.isOn = isOn
        self.name = name
        self.set = set
    }

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { set($0) })) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .accessibilityLabel(name ?? title)
    }
}

/// "iCloud Sync" and the line under it. Turning it on asks first, on a card
/// over the whole screen as "Remove Account" does: that is when macOS asks for
/// iCloud Drive, and a denial may not be undone (ADR 0005). A card in the
/// row would grow the screen past the height the panel measured, which cuts
/// off its buttons. Turning it off asks nothing; the local logs can write
/// this Mac's file again.
struct MacTotalsRow: View {
    let model: SettingsMacTotals
    let set: (Bool) -> Void
    @State private var confirming: Bool

    init(model: SettingsMacTotals, set: @escaping (Bool) -> Void, confirming: Bool = false) {
        self.model = model
        self.set = set
        _confirming = State(initialValue: confirming)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SwitchRow(title: SettingsMacTotals.title, isOn: model.isOn || confirming) { on in
                if on {
                    confirming = true
                } else {
                    confirming = false
                    set(false)
                }
            }
            ForEach(model.devices) { MacDeviceRow(device: $0) }
            if let note = model.note {
                if model.isWarning {
                    WarningText(text: note)
                } else {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .subscreenCard(confirming ? SubscreenCard(view: AnyView(card), cancel: { confirming = false }) : nil)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SettingsMacTotals.title).font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(SettingsMacTotals.confirmText).font(.callout).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsMacTotals.confirmDetails, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(CardStyle.note)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Button(SettingsMacTotals.cancelTitle) { confirming = false }
                    .buttonStyle(SheetButtonStyle())
                Button(SettingsMacTotals.confirmTitle) {
                    confirming = false
                    set(true)
                }
                .buttonStyle(SheetButtonStyle())
            }
            .padding(.top, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsMacTotals.title)
    }
}

/// What "Use Pasted Key" did.
enum PastedKey {
    case used
    case notAKey
    case notSaved
}

/// "Codex 로그인 사본" (ADR 0010): drawn only while `SettingsLoginSync.isShown`,
/// with its lines, the key buttons and the line on devices without the app.
/// The key moves between Macs by the clipboard, never through iCloud Drive.
/// "Remove Key" asks first, on a card over the whole screen as "iCloud Sync"
/// does: a key removed comes back only by copying it from another Mac.
struct LoginSyncRow: View {
    let model: SettingsLoginSync
    let actions: SettingsActions
    /// What the last key button did, until another is pressed.
    @State private var said: (text: String, isWarning: Bool)?
    @State private var confirmingRemoval: Bool

    init(model: SettingsLoginSync, actions: SettingsActions, confirmingRemoval: Bool = false) {
        self.model = model
        self.actions = actions
        _confirmingRemoval = State(initialValue: confirmingRemoval)
    }

    var body: some View {
        if model.isShown {
            VStack(alignment: .leading, spacing: 6) {
                Text(SettingsLoginSync.title)
                    .accessibilityAddTraits(.isHeader)
                ForEach(model.lines, id: \.self) { line in
                    if line.isWarning {
                        WarningText(text: line.text)
                    } else {
                        Text(line.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(model.buttons) { button($0) }
                    if let quiet = model.quietButton {
                        button(quiet).buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).underline()
                    }
                }
                .controlSize(.small)
                if let said {
                    if said.isWarning {
                        WarningText(text: said.text)
                    } else {
                        Text(said.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(SettingsLoginSync.footer).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .subscreenCard(confirmingRemoval ? SubscreenCard(view: AnyView(removalCard), cancel: { confirmingRemoval = false }) : nil)
        }
    }

    private func button(_ kind: SettingsLoginSync.KeyButton) -> Button<Text> {
        Button(kind.title) {
            switch kind {
            case .makeKey:
                said = actions.makeLoginSyncKey() ? (SettingsLoginSync.keyCopiedText, false) : (SettingsLoginSync.keyNotSavedText, true)
            case .pasteKey:
                switch actions.pasteLoginSyncKey() {
                case .used: said = (SettingsLoginSync.keyPastedText, false)
                case .notAKey: said = (SettingsLoginSync.notAKeyText, true)
                case .notSaved: said = (SettingsLoginSync.keyNotSavedText, true)
                }
            case .copyKey:
                said = actions.copyLoginSyncKey() ? (SettingsLoginSync.keyCopiedText, false) : nil
            case .useKeptKey:
                said = actions.useKeptLoginSyncKey() ? nil : (SettingsLoginSync.keyNotSavedText, true)
            case .removeKey:
                said = nil
                confirmingRemoval = true
            }
        }
    }

    private var removalCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SettingsLoginSync.KeyButton.removeKey.title).font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(SettingsLoginSync.removeConfirmText).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(SettingsLoginSync.cancelTitle) { confirmingRemoval = false }
                    .buttonStyle(SheetButtonStyle())
                Button(SettingsLoginSync.KeyButton.removeKey.title, role: .destructive) {
                    confirmingRemoval = false
                    said = actions.removeLoginSyncKey() ? nil : (SettingsLoginSync.keyNotRemovedText, true)
                }
                .buttonStyle(SheetButtonStyle())
            }
            .padding(.top, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsLoginSync.KeyButton.removeKey.title)
    }
}

/// One Mac under "iCloud Sync": its kind's icon, its name, and what it last sent.
private struct MacDeviceRow: View {
    let device: SettingsMacDevice

    var body: some View {
        HStack(spacing: 10) {
            // A Mac whose app does not say its kind gets the laptop.
            Image(systemName: device.kind == .desktop ? "desktopcomputer" : "laptopcomputer")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .opacity(device.isNamePending ? 0 : 1)
                .frame(width: 28, height: 28)
                .background(PanelFill(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if device.isNamePending {
                        // Holds the place of a name that comes with the file.
                        Text(verbatim: "MacBook Pro").redacted(reason: .placeholder)
                    } else {
                        Text(device.name).lineLimit(1).truncationMode(.middle)
                    }
                    if device.isThisMac { Tag(text: SettingsMacDevice.thisMacTag) }
                }
                if device.isWarning {
                    WarningText(text: device.detail)
                } else if device.isSyncing {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(device.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Text(device.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(device.accessibilityLabel)
    }
}

private struct ValueRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The version with one button beside it (`SettingsVersionUpdate`): "Check
/// Now" and what the last press found, until the panel opens again, or the
/// usage screen's update line with its next step.
private struct VersionRow: View {
    let general: SettingsGeneral
    let actions: SettingsActions

    var body: some View {
        let update = general.update
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(general.versionLine)
                Spacer(minLength: 8)
                Button(update.button.title) { press(update.button.action) }
                    .controlSize(.small)
                    .disabled(update.button.action == nil)
                    .accessibilityLabel(update.button.name)
            }
            ForEach(update.notes, id: \.self) { note in
                switch note.tone {
                case .warning:
                    WarningText(text: note.text)
                case .progress:
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(note.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                case .plain:
                    Text(note.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func press(_ action: SettingsVersionUpdate.Action?) {
        switch action {
        case .checkNow: actions.checkUpdatesNow()
        case .press(let press): actions.pressUpdate(press)
        case nil: break
        }
    }
}

/// The Account rows in the user's order. Only a row's ≡ handle starts a
/// drag; the rest of the row is a button to the Account's screen.
/// `List.onMove` is not used: it lets a drag start anywhere in the row.
///
/// The drag is a gesture inside the panel, not a system drag, so nothing
/// leaves the panel and no other app is handed text. While it runs the row
/// is drawn as a card lifted over the list that follows the pointer, and the
/// other rows are drawn in `AccountDrag.shown`, stepping aside around the
/// row's gap. Letting go on the list saves once and the card settles into
/// the gap; letting go off the list, or a gesture cut short, puts the rows
/// back unsaved.
private struct AccountListView: View {
    static let spacing: CGFloat = 2
    /// Room above the first row and below the last that still counts as the list.
    static let margin: CGFloat = 8
    static let layout = AccountDrag.Layout(rowHeight: Double(AccountRowView.height), spacing: Double(spacing))
    static let space = "accountList"

    let rows: [SettingsAccountRow]
    /// Nil while the first search for Accounts runs: the space stays blank.
    let emptyText: String?
    let logo: (Provider, String?) -> NSImage?
    let actions: SettingsActions
    @State private var dragging: HandleDrag?
    @State private var width: CGFloat = 0
    /// Watches for Esc while a row is lifted.
    @State private var escapeMonitor: Any?
    /// Esc put the row back while the button is still down: the rest of
    /// that gesture moves nothing.
    @State private var ignoresGesture = false
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.Environment(\.panelPageLeaving) private var pageLeaving
    /// `pageLeaving` kept in state, which the settle task reads as it is
    /// when the task wakes, not as the view was when the task began.
    @State private var leaving = false

    init(rows: [SettingsAccountRow], emptyText: String?, logo: @escaping (Provider, String?) -> NSImage?, actions: SettingsActions, drag: AccountDrag? = nil) {
        self.rows = rows
        self.emptyText = emptyText
        self.logo = logo
        self.actions = actions
        _dragging = State(initialValue: drag.map { HandleDrag(state: $0) })
    }

    private var stepAside: Animation? { reduceMotion ? nil : .easeOut(duration: 0.16) }

    var body: some View {
        list.onChange(of: rows.map(\.id)) { _, ids in rowsChanged(ids) }
            .onChange(of: pageLeaving, initial: true) { was, now in
                leaving = now
                // Back on the window before the slide ended: a settled card goes now.
                if was, !now, dragging?.state.isReleased == true {
                    dragging = nil
                    stopWatchingEscape()
                }
            }
    }

    @ViewBuilder private var list: some View {
        if rows.isEmpty {
            Text(emptyText ?? "")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 40)
        } else {
            let ids = rows.map(\.id)
            let drag = current(ids)
            let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let shown = drag.map { $0.state.shown.compactMap { byID[$0] } } ?? rows
            let gap = drag?.state.gapIndex
            VStack(spacing: Self.spacing) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                    AccountRowView(
                        row: row, logo: logo(row.provider, row.badge), actions: actions, isGap: index == gap,
                        onDrag: { value in follow(row.id, value) },
                        onRelease: { value in release(at: value.location) },
                        onCut: { cutShort() },
                        move: { by in move(row.id, by: by) }
                    )
                }
            }
            .overlay(alignment: .topLeading) {
                if let drag, let row = byID[drag.state.dragged] {
                    AccountRowCard(row: row, logo: logo(row.provider, row.badge))
                        .offset(y: CGFloat(drag.state.cardTop(layout: Self.layout, margin: Double(Self.margin))))
                        // The card stays under the pointer while rows step aside;
                        // only its settling into the gap is animated.
                        .transaction { if !drag.state.isReleased { $0.animation = nil } }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .coordinateSpace(.named(Self.space))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onDisappear { stopWatchingEscape() }
        }
    }

    private func isOnList(_ point: CGPoint) -> Bool {
        Self.layout.contains(x: Double(point.x), y: Double(point.y), width: Double(width), rows: rows.count, margin: Double(Self.margin))
    }

    /// The handle moved with the button down: lifts the row on the first
    /// move, then moves the card and lets the rows step aside.
    private func follow(_ id: String, _ value: DragGesture.Value) {
        guard !ignoresGesture else { return }
        let ids = rows.map(\.id)
        if let held = current(ids), held.state.dragged == id, !held.state.isReleased {
            dragging = held
        } else {
            guard let lifted = AccountDrag(ids: ids, dragging: id, liftedAt: Double(value.startLocation.y), layout: Self.layout) else { return }
            dragging = HandleDrag(state: lifted)
            watchEscape()
        }
        guard var next = dragging else { return }
        next.state.move(to: Double(value.location.y), onList: isOnList(value.location), layout: Self.layout)
        if next.state.shown != dragging?.state.shown {
            withAnimation(stepAside) { dragging = next }
        } else {
            dragging = next
        }
    }

    private func release(at point: CGPoint) {
        guard var landing = current(rows.map(\.id)), !landing.state.isReleased else { return }
        let onList = isOnList(point)
        landing.state.move(to: Double(point.y), onList: onList, layout: Self.layout)
        landing.state.release(onList: onList, save: actions.move)
        settle(landing)
    }

    /// The gesture ended without a release (the window lost the mouse): the
    /// first order, nothing saved. Checked a turn later, since a release that
    /// ends the gesture the usual way arrives with its state reset.
    private func cutShort() {
        DispatchQueue.main.async {
            ignoresGesture = false
            guard var cut = dragging, !cut.state.isReleased else { return }
            cut.state.cancel()
            settle(cut)
        }
    }

    /// `dragging` over the rows as listed now (`AccountDrag.relist`), so the
    /// card, the gap and a drop's save all go by one order of the current
    /// rows. Nil when there is nothing to draw: no drag, or a finished one
    /// whose rows are no longer listed.
    private func current(_ ids: [String]) -> HandleDrag? {
        guard var drag = dragging else { return nil }
        drag.state.relist(ids, layout: Self.layout)
        guard !drag.state.isReleased || drag.state.original == ids || drag.state.shown == ids else { return nil }
        return drag
    }

    /// A refresh changed the rows while a row is lifted: the drag goes on
    /// over them, or ends unsaved when its own row is gone. Kept in
    /// `dragging` so a later refresh that lists the row again does not pick
    /// a cancelled drag back up.
    private func rowsChanged(_ ids: [String]) {
        guard var drag = dragging, !drag.state.isReleased else { return }
        drag.state.relist(ids, layout: Self.layout)
        if drag.state.isReleased {
            settle(drag)
        } else {
            withAnimation(stepAside) { dragging = drag }
        }
    }

    /// Lets the card glide into its gap, then draws the rows plainly again.
    private func settle(_ drag: HandleDrag) {
        withAnimation(stepAside) { dragging = drag }
        let token = drag.token
        let reduceMotion = reduceMotion
        Task { @MainActor in
            if !reduceMotion { try? await Task.sleep(for: .milliseconds(180)) }
            // A page sliding out shows the card as it was let go.
            if dragging?.token == token, !leaving {
                dragging = nil
                stopWatchingEscape()
            }
        }
    }

    /// Esc while a row is lifted puts it back unsaved and is kept from the
    /// panel, which would otherwise close on it.
    private func watchEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard var put = dragging, !put.state.isReleased else { return false }
                put.state.cancel()
                ignoresGesture = true
                settle(put)
                return true
            }
            return handled ? nil : event
        }
    }

    private func stopWatchingEscape() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    /// The handle's accessibility actions move a row one place up or down.
    private func move(_ id: String, by step: Int) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let target = index + step
        guard rows.indices.contains(target) else { return }
        actions.move(rows.map(\.id), IndexSet(integer: index), step > 0 ? target + 1 : target)
    }
}

/// One drag started on a ≡ handle, told apart from the next one by its token.
private struct HandleDrag: Equatable {
    var state: AccountDrag
    let token = UUID()
}

private struct AccountRowView: View {
    static let height: CGFloat = 40

    let row: SettingsAccountRow
    let logo: NSImage?
    let actions: SettingsActions
    /// The dragged row's place while its card is lifted: drawn empty.
    var isGap = false
    let onDrag: (DragGesture.Value) -> Void
    let onRelease: (DragGesture.Value) -> Void
    let onCut: () -> Void
    let move: (Int) -> Void
    @GestureState private var held = false

    var body: some View {
        // No gap between the handle and the button: the button's own leading
        // padding takes the space, so a click right of the handle opens the screen.
        HStack(spacing: 0) {
            AccountRowHandle(isClear: isGap)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named(AccountListView.space))
                        .updating($held) { _, held, _ in held = true }
                        .onChanged(onDrag)
                        .onEnded(onRelease)
                )
                .onChange(of: held) { _, isHeld in if !isHeld { onCut() } }
                .accessibilityElement()
                .accessibilityLabel(row.handleName)
                .accessibilityAction(named: localized("위로 옮기기", en: "Move Up")) { move(-1) }
                .accessibilityAction(named: localized("아래로 옮기기", en: "Move Down")) { move(1) }
            Button { actions.openAccount(row.id) } label: {
                AccountRowContent(row: row, logo: logo)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.openName)
            .opacity(isGap ? 0 : 1)
        }
    }
}

/// The ≡ glyph at a row's left. Cleared rather than faded out in the gap:
/// a view at opacity 0 stops taking the mouse, and the row's handle carries
/// the drag.
private struct AccountRowHandle: View {
    var isClear = false

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .foregroundStyle(isClear ? AnyShapeStyle(.clear) : AnyShapeStyle(.tertiary))
            .frame(width: 18, height: AccountRowView.height)
    }
}

/// What a row shows right of its handle: logo, name and tags, the email line,
/// the status and the chevron. The row and its lifted card both draw this, so
/// the card is the row as listed and its text does not jump as it settles.
private struct AccountRowContent: View {
    let row: SettingsAccountRow
    let logo: NSImage?

    var body: some View {
        HStack(spacing: 8) {
            if let logo {
                Image(nsImage: logo).resizable().renderingMode(.template).frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(row.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    ForEach([row.addedTag, row.copyTag, row.hiddenTag].compactMap { $0 }, id: \.self) { Tag(text: $0) }
                }
                Text(row.subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if let status = row.status { WarningText(text: status) .fixedSize() }
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.leading, 8)
        .frame(height: AccountRowView.height)
        .opacity(row.isShown ? 1 : 0.55)
    }
}

/// The dragged row lifted over the list: the row as listed, at the row's
/// width and height, on the floating card's surface, so it reads as above the
/// rows it passes.
private struct AccountRowCard: View {
    static let cornerRadius: CGFloat = 8
    /// How far the card's surface reaches past the row on each side, so the
    /// handle and the chevron do not touch its edge while the text stays
    /// where the row has it.
    static let outset: CGFloat = 6

    let row: SettingsAccountRow
    let logo: NSImage?

    var body: some View {
        HStack(spacing: 0) {
            AccountRowHandle()
            AccountRowContent(row: row, logo: logo)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.outset)
        .modifier(FloatingCardSurface(cornerRadius: Self.cornerRadius))
        .padding(.horizontal, -Self.outset)
    }
}

private struct Tag: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 10)).lineLimit(1).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(PanelFill(0.10), in: Capsule())
    }
}

/// An orange triangle and a caption, the panel's warning colour.
struct WarningText: View {
    let text: String
    @SwiftUI.Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(Color(rgb: Palette.warning(scheme.appearance)))
        .accessibilityElement(children: .combine)
    }
}

/// One Account's screen: name, badge, folder, the show switch,
/// the "Model limits" switches, its warnings and actions. Each keystroke is
/// saved, so leaving the screen needs no confirming.
struct AccountScreenView: View {
    let row: SettingsAccountRow
    let actions: SettingsActions
    @State private var name: String
    @State private var badge: String
    /// The "Remove Account" confirmation while it is up.
    @State private var confirming: RemovalConfirmation?
    /// "Remove" was pressed and the removal has not ended.
    @State private var removing: Bool
    @State private var removalFailure: String?
    /// The sign-out failed: the card offers "Remove Without Signing Out".
    @State private var offersWithoutSignOut: Bool
    /// How the last removal from this card ended, while its card is up.
    @State private var ending: RemovalResult?
    /// Where the keys go on the screen: the card takes them while it is up,
    /// and gives them back to "Remove Account" when it is cancelled.
    @FocusState private var focus: Field?
    /// The card was cancelled: "Remove Account" takes the focus back once the
    /// screen under the card is on again (`subscreenCardUp`).
    @State private var refocusRemove = false
    @SwiftUI.Environment(\.subscreenCardUp) private var underCard

    private enum Field: Hashable {
        case name, badge, remove
    }

    /// `confirming`, `removing` and `removalFailure` draw a confirmation
    /// as it stands, for a still picture of the screen; `removalEnding`
    /// draws the card a removal ended on, its line and buttons as it says.
    init(row: SettingsAccountRow, actions: SettingsActions, confirming: RemovalConfirmation? = nil, removing: Bool = false,
         removalFailure: String? = nil, removalEnding: RemovalResult? = nil) {
        self.row = row
        self.actions = actions
        _name = State(initialValue: row.info.name)
        _badge = State(initialValue: row.info.badge)
        _confirming = State(initialValue: confirming)
        _removing = State(initialValue: removing)
        _removalFailure = State(initialValue: removalEnding?.failureText ?? removalFailure)
        _offersWithoutSignOut = State(initialValue: removalEnding?.offersRemovalWithoutSignOut ?? false)
        _ending = State(initialValue: removalEnding)
    }

    /// The removal forgot the Account and the card says what went wrong: its
    /// only way on is "OK", whatever the Account's buttons would offer now.
    private var endsWithAcknowledgement: Bool { ending?.holdsAccountScreen == true }

    private var info: SettingsAccountInfo { row.info }
    private var offersRemoval: Bool { info.canRemove && actions.offersRemoval(row.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSection(title: nil) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        Text(SettingsAccountInfo.nameTitle).foregroundStyle(.secondary)
                        TextField(SettingsAccountInfo.nameTitle, text: $name, prompt: Text(info.namePlaceholder))
                            .labelsHidden()
                            .focused($focus, equals: .name)
                            .accessibilityLabel(row.spokenName + " " + SettingsAccountInfo.nameTitle)
                            .onChange(of: name) { _, typed in actions.setName(row.id, typed) }
                    }
                    GridRow {
                        Text(SettingsAccountInfo.badgeTitle).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField(SettingsAccountInfo.badgeTitle, text: $badge)
                                .labelsHidden()
                                .focused($focus, equals: .badge)
                                .frame(width: 36)
                                .multilineTextAlignment(.center)
                                .accessibilityLabel(row.spokenName + " " + SettingsAccountInfo.badgeTitle)
                                .onChange(of: badge) { _, typed in
                                    // One letter: a new keystroke replaces the old one.
                                    let letter = typed.last.map { String($0).uppercased() } ?? ""
                                    if letter != typed { badge = letter } else { actions.setBadge(row.id, letter) }
                                }
                            Text(SettingsAccountInfo.badgeHelp).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let warning = info.badgeWarning {
                        GridRow {
                            Color.clear.frame(width: 1, height: 1)
                            // One line at its own width: the grid measures a
                            // wrapping text at a narrow width first and keeps
                            // the height of those lines as a blank above it.
                            WarningText(text: warning).fixedSize()
                        }
                    }
                    GridRow {
                        Text(SettingsAccountInfo.folderTitle).foregroundStyle(.secondary)
                        Text(info.folder).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    }
                }
                Divider().opacity(0.5)
                SwitchRow(title: SettingsAccountRow.showTitle, isOn: row.isShown, name: row.showSwitchName) { actions.setShown(row.id, $0) }
            }
            if !row.modelLimits.isEmpty {
                SettingsSection(title: SettingsAccountRow.modelLimitsTitle) {
                    ForEach(row.modelLimits) { limit in
                        SwitchRow(title: limit.title, isOn: limit.isOn, name: limit.switchName) { actions.setModelLimit(row.id, limit.id, $0) }
                    }
                }
            }
            if let sync = row.loginSync {
                SettingsSection(title: SettingsAccountLoginSync.sectionTitle) {
                    if sync.offersReceives {
                        SwitchRow(title: SettingsAccountLoginSync.receivesTitle, isOn: sync.receives, name: sync.receivesSwitchName) { actions.setReceivesLogin(row.id, $0) }
                        Text(SettingsAccountLoginSync.receivesHelp).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let status = sync.status {
                        if sync.isWarning {
                            WarningText(text: status)
                        } else {
                            Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if row.copyWarning != nil || row.offersRelogin || offersRemoval {
                VStack(alignment: .leading, spacing: 10) {
                    if let warning = row.copyWarning { WarningText(text: warning) }
                    if let status = row.status {
                        HStack(spacing: 8) {
                            WarningText(text: status)
                            Spacer()
                            Button(SettingsAccountRow.reloginTitle) { actions.relogin(row.id) }
                                .controlSize(.small)
                                .accessibilityLabel(row.reloginName)
                        }
                    }
                    if offersRemoval {
                        Button(RemovalConfirmation.openTitle) {
                            removalFailure = nil
                            offersWithoutSignOut = false
                            ending = nil
                            // A field still editing under the card would go on taking keys.
                            focus = nil
                            confirming = actions.removalConfirmation(row.id)
                        }
                        .controlSize(.small)
                        .focused($focus, equals: .remove)
                        .disabled(!actions.mayRemove(row.id))
                        .accessibilityLabel(RemovalConfirmation.openName(row.spokenName))
                    }
                }
            }
        }
        // The Account is gone from the app once its removal forgot it, and
        // with it the button: the card stays on its own say.
        .subscreenCard(offersRemoval || endsWithAcknowledgement ? confirming.map { SubscreenCard(view: AnyView(removalCard($0)), cancel: cancelRemoval) } : nil)
        .onChange(of: underCard) { _, up in
            guard !up, refocusRemove else { return }
            refocusRemove = false
            // Next turn: the controls turn on with this update. Where the
            // button takes no focus, SwiftUI hands it to the first field
            // instead, and `focus` does not say so yet; the window's own
            // responder does. Nothing is focused then, so the next keystroke
            // edits nothing.
            DispatchQueue.main.async {
                focus = .remove
                DispatchQueue.main.async {
                    if let window = NSApp.keyWindow, window.firstResponder is NSText {
                        window.makeFirstResponder(nil)
                    }
                }
            }
        }
    }

    /// Floated over the middle of the panel (`SubscreenOverlay`), not drawn
    /// in the scrolling screen, so it is in sight and clickable however tall
    /// the screen is; not a window or sheet, so the panel stays open while it
    /// is up. Return and Esc cancel, as for a default "Cancel" button, through
    /// the card layer (`SubscreenCard.cancel`) rather than a key shortcut on
    /// the button: no key takes an Account off, only pressing "Remove" itself
    /// does. The two buttons are the login screens' grey buttons side by side
    /// at one width, "Remove" in red. While the removal runs both are off and
    /// Return and Esc do nothing (`cancelRemoval`). A removal that forgot
    /// the Account yet ends with a line (`RemovalResult.holdsAccountScreen`)
    /// leaves only "OK", which Return and Esc press too.
    private func removalCard(_ confirmation: RemovalConfirmation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
                Text(confirmation.title).font(.headline)
                    .lineLimit(2).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Text(confirmation.note).font(.callout).fixedSize(horizontal: false, vertical: true)
                if removing && !offersWithoutSignOut && confirmation.signsOut {
                    HStack(spacing: 6) {
                        ActivitySpinner()
                        Text(RemovalConfirmation.signingOut).font(.caption).foregroundStyle(CardStyle.note)
                    }
                    .accessibilityElement(children: .combine)
                } else if let failure = removalFailure {
                    CardFailureText(text: failure)
                }
                if endsWithAcknowledgement {
                    // Its own grey button, as wide as the two it stands in for.
                    Button(RemovalConfirmation.acknowledgeTitle, action: cancelRemoval)
                        .buttonStyle(SheetButtonStyle())
                        .accessibilityLabel(RemovalConfirmation.acknowledgeTitle)
                        .padding(.top, 4)
                } else {
                    HStack(spacing: 8) {
                        Button(RemovalConfirmation.cancelTitle, action: cancelRemoval)
                            .buttonStyle(SheetButtonStyle())
                            .disabled(removing)
                        Button(RemovalConfirmation.removeTitle, role: .destructive, action: startRemoval)
                            .buttonStyle(SheetButtonStyle())
                            .disabled(removing || !actions.mayRemove(row.id))
                            .accessibilityLabel(RemovalConfirmation.removeName(row.spokenName))
                    }
                    .padding(.top, 4)
                    if offersWithoutSignOut {
                        // A grey button of its own row, not the default: no key
                        // presses it, as no key presses "Remove".
                        Button(RemovalConfirmation.removeWithoutSignOutTitle, action: startRemovalWithoutSignOut)
                            .buttonStyle(SheetButtonStyle())
                            .disabled(removing || !actions.mayRemove(row.id))
                            .accessibilityLabel(RemovalConfirmation.removeWithoutSignOutName(row.spokenName))
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(confirmation.title)
    }

    /// The removal belongs to the app (`SettingsActions.remove`): the panel
    /// closing, and this screen with it, does not stop it halfway.
    private func startRemoval() {
        guard !removing else { return }
        removalFailure = nil
        offersWithoutSignOut = false
        ending = nil
        run(actions.remove)
    }

    /// No second confirmation. The failure line and
    /// the buttons stay, all off, while the folder is moved; nothing is signed
    /// out, so no "Signing out…".
    private func startRemovalWithoutSignOut() {
        run(actions.removeWithoutSignOut)
    }

    private func run(_ removal: @escaping (String) async -> RemovalResult?) {
        guard !removing else { return }
        removing = true
        let id = row.id
        Task { @MainActor in
            let result = await removal(id)
            removing = false
            if let text = result?.failureText {
                removalFailure = text
                offersWithoutSignOut = result?.offersRemovalWithoutSignOut ?? false
                ending = result
            } else {
                confirming = nil
            }
        }
    }

    /// Also what Return and Esc do on the card. Nothing while the removal runs:
    /// the card stays until it ends, and the key goes nowhere else. On a card
    /// that ends with "OK" the Account is already forgotten: the panel
    /// leaves its screen, card and all, so the card is not taken down first.
    private func cancelRemoval() {
        guard !removing else { return }
        if endsWithAcknowledgement { return actions.closeRemovalEnding(row.id) }
        confirming = nil
        removalFailure = nil
        offersWithoutSignOut = false
        refocusRemove = true
    }
}

/// A failure on the "Remove Account" card: the warning triangle in the panel's
/// warning colour, the words in `CardStyle.note`, as the warning colour
/// itself falls under 4.5:1 on the light card.
private struct CardFailureText: View {
    let text: String
    @SwiftUI.Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color(rgb: Palette.warning(scheme.appearance)))
                .accessibilityHidden(true)
            Text(text).foregroundStyle(CardStyle.note).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }
}

/// The "Remove Account" card sits on glass over a dimmed screen, where the system's
/// secondary text falls under 4.5:1.
private enum CardStyle {
    /// Small notes on the card: still below the title by size, but darker
    /// than `.secondary` so they hold 4.5:1 on the light card.
    static let note = Color.primary.opacity(0.78)
}

