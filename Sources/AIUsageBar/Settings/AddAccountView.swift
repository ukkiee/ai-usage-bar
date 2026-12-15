import AppKit
import SwiftUI
import UsageCore

/// What the name screen does when the user acts. The app runs the flow.
struct AddAccountActions {
    var setName: (String) -> Void = { _ in }
    /// "Continue": makes the folder and starts the login.
    var logIn: () -> Void = {}
}

/// The look the add-account screens (service, name, login) and "Sign In Again"
/// share: the logo and title at the left with one line under the title, a
/// round button at the top right (the X) or left ("‹"), and full-width
/// buttons with the next step in the accent colour.
enum SheetLook {
    /// The panel head's logo size, so a service reads the same here and there.
    static let logoSide: CGFloat = 32
    static let titleFont = Font.system(size: 16, weight: .semibold)
    static let subtitleFont = Font.system(size: 12.5)
    static let buttonHeight: CGFloat = 30
    static let buttonRadius: CGFloat = 8
    static let fieldHeight: CGFloat = 40
    static let fieldRadius: CGFloat = 10
    /// The device code's box: room for the code in large type.
    static let deviceCodeHeight: CGFloat = 52
    /// The grey fills: buttons a step above the panel, fields a step lower, so
    /// what you press and what you type into do not look alike.
    static let buttonFill: Double = 0.12
    static let fieldFill: Double = 0.06
    static let fieldOutline: Double = 0.16
}

/// The title and the line under it, left aligned.
struct SheetHeadText: View {
    let title: String
    let subtitle: String
    var subtitleTruncation: Text.TruncationMode = .tail

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(SheetLook.titleFont).lineLimit(1).truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(SheetLook.subtitleFont).foregroundStyle(.secondary)
                .lineLimit(subtitleTruncation == .middle ? 1 : nil).truncationMode(subtitleTruncation)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A full-width button: the accent fill for the step to take next, grey for
/// the others. `compact` fits its label instead, for a button inside a field.
/// A grey button with the destructive role takes a red label.
/// Drawn by hand rather than as an AppKit button, which ImageRenderer leaves
/// blank and which cannot take the accent fill at full width.
struct SheetButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, prominent: prominent, compact: compact)
    }

    /// The red of a destructive label. The system red falls to about 2.3:1
    /// to 3.3:1 on the grey fill over the card, so the light look takes a
    /// darker red and the dark look a lighter one, each 4.5:1 or more there.
    static func destructiveLabel(_ scheme: ColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(srgbRed: 1.0, green: 0x9C / 255.0, blue: 0x96 / 255.0, alpha: 1)
            : NSColor(srgbRed: 0x9F / 255.0, green: 0x0A / 255.0, blue: 0x0F / 255.0, alpha: 1)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        let compact: Bool
        @SwiftUI.Environment(\.isEnabled) private var isEnabled
        @SwiftUI.Environment(\.colorScheme) private var scheme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: compact ? 7 : SheetLook.buttonRadius, style: .continuous)
            configuration.label
                .font(.system(size: compact ? 12 : 13, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(labelStyle)
                .padding(.horizontal, compact ? 10 : 12)
                .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 26 : SheetLook.buttonHeight)
                .background(shape.fill(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(SheetLook.buttonFill))))
                .contentShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
        }

        private var labelStyle: AnyShapeStyle {
            if prominent { return AnyShapeStyle(Color.white) }
            if configuration.role == .destructive { return AnyShapeStyle(Color(nsColor: SheetButtonStyle.destructiveLabel(scheme))) }
            return AnyShapeStyle(.primary)
        }
    }
}

/// The small spinner of a wait. A copy laid out only to measure
/// (`panelMeasuring`) takes a still box of the same size, so measuring
/// starts no animation.
struct ActivitySpinner: View {
    static let side: CGFloat = 16
    @SwiftUI.Environment(\.panelMeasuring) private var measuring

    var body: some View {
        if measuring {
            Color.clear.frame(width: Self.side, height: Self.side)
        } else {
            ProgressView().controlSize(.small).frame(width: Self.side, height: Self.side)
        }
    }
}

/// A large rounded field box: the text field fills it, `trailing` (a
/// button) sits inside at the right.
struct SheetField<Trailing: View>: View {
    let field: AnyView
    var isFocused = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SheetLook.fieldRadius, style: .continuous)
        HStack(spacing: 8) {
            field.textFieldStyle(.plain)
            trailing
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .frame(height: SheetLook.fieldHeight)
        .background(shape.fill(.primary.opacity(SheetLook.fieldFill)))
        .overlay(shape.strokeBorder(isFocused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(SheetLook.fieldOutline)), lineWidth: 1))
    }
}

/// "Add Account"'s first screen: the services to log in to, and "Add Existing Folder…"
/// under them. The screen draws its own title; the header keeps only "‹".
struct AddAccountServiceView: View {
    /// Why the last folder picked was refused.
    var folderRefusal: String?
    var logo: (Provider) -> NSImage? = { _ in nil }
    var onPick: (Provider) -> Void = { _ in }
    var onAddFolder: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeadText(title: SettingsModel.addAccountTitle, subtitle: AddAccountScreens.servicesGuide)
            VStack(spacing: 0) {
                row(.claude)
                Divider().padding(.leading, 42)
                row(.codex)
            }
            .background(RoundedRectangle(cornerRadius: SheetLook.fieldRadius, style: .continuous).fill(.primary.opacity(SheetLook.fieldFill)))
            .overlay(RoundedRectangle(cornerRadius: SheetLook.fieldRadius, style: .continuous).strokeBorder(.primary.opacity(SheetLook.fieldOutline), lineWidth: 1))
            .padding(.top, 16)
            Button(action: onAddFolder) {
                Label(SettingsModel.addFolderTitle, systemImage: "folder")
            }
            .buttonStyle(SheetButtonStyle())
            .padding(.top, 10)
            if let folderRefusal {
                WarningText(text: folderRefusal).padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .preference(key: SubscreenOwnsTitle.self, value: true)
    }

    private func row(_ provider: Provider) -> some View {
        Button { onPick(provider) } label: {
            HStack(spacing: 10) {
                ServiceLogo(image: logo(provider), size: 20)
                Text(AddAccountScreens.serviceName(provider)).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AddAccountScreens.serviceName(provider))
    }
}

/// "Add Account"'s name screen: the service's logo and title with the folder the
/// name makes under it, the name (the next free one to start with), what it
/// shares, and "Continue". The header keeps only "‹".
struct AddAccountNameView: View {
    let sheet: AddAccountSheet
    var actions = AddAccountActions()
    var logo: @MainActor (Provider) -> NSImage? = { BadgeIcon.image(for: $0, badge: nil) }
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ServiceLogo(image: logo(sheet.provider), size: SheetLook.logoSide)
            SheetHeadText(title: AddAccountScreens.nameTitle(sheet.provider), subtitle: sheet.folderText, subtitleTruncation: .middle)
                .padding(.top, 12)
            Text(AddAccountSheet.nameTitle).font(.caption).foregroundStyle(.secondary)
                .accessibilityHidden(true)
                .padding(.top, 16)
                .padding(.bottom, 4)
            // Every edit goes to the flow from the setter: `onChange(of:)`
            // compares with `==`, which takes "K" and the Kelvin sign as one.
            SheetField(field: AnyView(
                TextField(AddAccountSheet.nameTitle, text: Binding(get: { sheet.name }, set: { actions.setName($0) }), prompt: Text(AddAccountSheet.nameTitle))
                    .font(.system(size: 14))
                    .focused($nameFocused)
            ), isFocused: nameFocused) { EmptyView() }
                .disabled(sheet.phase == .running || sheet.phase == .clearingLeftoverLogin)
            if !sheet.hint.isEmpty {
                Text(sheet.hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            if let problem = sheet.problem {
                WarningText(text: problem).padding(.top, 8)
            }
            if case .failed(let reason) = sheet.phase {
                WarningText(text: reason).padding(.top, 8)
            }
            if let waiting {
                HStack(spacing: 6) {
                    ActivitySpinner()
                    Text(waiting).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .padding(.top, 8)
            }
            // No Esc shortcut: Esc closes the panel from every screen.
            Button(AddAccountScreens.continueTitle, action: actions.logIn)
                .buttonStyle(SheetButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!sheet.canLogIn || sheet.phase == .running || waiting != nil)
                .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .preference(key: SubscreenOwnsTitle.self, value: true)
    }

    /// What the press waits for before anything is made, with "Continue" off.
    private var waiting: String? {
        if sheet.phase == .clearingLeftoverLogin { return AddAccountSheet.clearingLeftoverText }
        return sheet.waitsForEarlierFlow ? AddAccountSheet.earlierFlowText : nil
    }
}

/// What the login screen does when the user acts.
struct LoginActions {
    var setCode: (String) -> Void = { _ in }
    /// The field's code to the CLI (Return in the field).
    var sendCode: () -> Void = {}
    /// "Paste": the clipboard's text into the field, then sent.
    var paste: () -> Void = {}
    var copyLink: () -> Void = {}
    var openBrowser: () -> Void = {}
    /// "Sign In with Browser": starts the CLI, tries again after a failure, or
    /// leaves the device code for the browser.
    var start: () -> Void = {}
    /// "Sign In with Device Code" (Codex): the same screen, with a code for another device.
    var useDeviceCode: () -> Void = {}
    /// "Copy Code": the device code to the clipboard.
    var copyCode: (String) -> Void = { code in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
    }
    /// The X: stops the login and leaves the screen. A new Account's folder is
    /// then judged by `NewAccountFolder`, which moves it to the Trash only when
    /// this flow made it, it holds no login, and no Account or other login
    /// uses it; "Sign In Again" keeps its folder.
    var cancel: () -> Void = {}
}

/// The login screen of a new Account and of "Sign In Again": no header, the logo
/// and title at the left and the X at the top right. The steps run top to
/// bottom in the order they are taken: the browser buttons, then (Claude) the
/// code the browser shows, then the wait. With a device code (Codex) the
/// steps are the address to open elsewhere and the code to enter there.
struct LoginView: View {
    let screen: LoginScreen
    let sheet: AddAccountSheet
    var logo: (Provider) -> NSImage? = { _ in nil }
    var actions = LoginActions()
    /// Past this height the screen scrolls; nil lets it take what it needs.
    /// `LoginView.fitted` works it out from the panel's height cap.
    var contentMaxHeight: CGFloat?
    @FocusState private var codeFocused: Bool

    private var isRunning: Bool { sheet.phase == .running }
    /// The server took no device code: only its warning and the way back.
    private var onlyBrowserLeft: Bool { screen.deviceCodeUnavailable && !isRunning }
    private var showsDeviceCode: Bool { screen.method == .deviceCode && !onlyBrowserLeft }

    /// One structure whether it scrolls or not: a screen that starts or stops
    /// scrolling while the code field is being edited (a refused paste adds
    /// a line) keeps that field, its focus and its Return. Without a limit
    /// the scroll view takes the height of the steps and does not scroll.
    var body: some View {
        ScrollView(.vertical) { steps }
            .scrollDisabled(contentMaxHeight == nil)
            .fixedSize(horizontal: false, vertical: contentMaxHeight == nil)
            .frame(height: contentMaxHeight)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                ServiceLogo(image: logo(screen.provider), size: SheetLook.logoSide)
                Spacer(minLength: 0)
                RoundIconButton(systemName: "xmark", name: LoginScreen.cancelName, action: actions.cancel)
            }
            SheetHeadText(title: screen.title, subtitle: showsDeviceCode ? LoginScreen.deviceCodeGuide : LoginScreen.guide)
                .padding(.top, 12)
            if showsDeviceCode {
                deviceCodeSteps
            } else if !onlyBrowserLeft {
                browserSteps
            }
            VStack(alignment: .leading, spacing: 4) {
                if let problem = screen.problem, isRunning {
                    WarningText(text: problem)
                }
                if let problem = sheet.problem {
                    WarningText(text: problem)
                }
                if case .failed(let reason) = sheet.phase {
                    WarningText(text: reason)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            Group {
                if isRunning {
                    HStack(spacing: 8) {
                        ActivitySpinner()
                        Text(screen.method == .deviceCode ? LoginScreen.deviceCodeWaitingText : LoginScreen.waitingText)
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Button(AddAccountSheet.logInTitle, action: actions.start)
                        .buttonStyle(SheetButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!sheet.canLogIn)
                }
            }
            .frame(minHeight: SheetLook.buttonHeight)
            .padding(.top, 4)
            otherWay
        }
        .padding(16)
        .frame(width: PanelView.width, alignment: .top)
    }

    /// The link buttons, then the code field for Claude.
    @ViewBuilder private var browserSteps: some View {
        linkButtons.padding(.top, 18)
        if screen.hasCodeField {
            Text(LoginScreen.codeTitle).font(.caption).foregroundStyle(.secondary)
                .accessibilityHidden(true)
                .padding(.top, 16)
                .padding(.bottom, 4)
            SheetField(field: AnyView(
                TextField(LoginScreen.codeTitle, text: Binding(get: { screen.code }, set: { actions.setCode($0) }), prompt: Text(LoginScreen.codePlaceholder))
                    .font(.system(size: 14, weight: .medium))
                    .focused($codeFocused)
                    .onSubmit(actions.sendCode)
            ), isFocused: codeFocused) {
                Button(LoginScreen.pasteTitle, action: actions.paste)
                    .buttonStyle(SheetButtonStyle(compact: true))
            }
            .disabled(!isRunning || !screen.canSendCode)
        }
    }

    /// The address with its link buttons, then the code in large type with
    /// "Copy Code" inside its box, then the caution the CLI gives.
    @ViewBuilder private var deviceCodeSteps: some View {
        Text(LoginScreen.deviceCodeAddressTitle).font(.caption).foregroundStyle(.secondary)
            .accessibilityHidden(true)
            .padding(.top, 16)
            .padding(.bottom, 4)
        Text(screen.link ?? "…")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(screen.link == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .lineLimit(1).truncationMode(.middle)
            .textSelection(.enabled)
            .accessibilityLabel(LoginScreen.deviceCodeAddressTitle)
            .accessibilityValue(screen.link ?? "")
        linkButtons.padding(.top, 8)
        Text(LoginScreen.deviceCodeCodeTitle).font(.caption).foregroundStyle(.secondary)
            .accessibilityHidden(true)
            .padding(.top, 16)
            .padding(.bottom, 4)
        let shape = RoundedRectangle(cornerRadius: SheetLook.fieldRadius, style: .continuous)
        HStack(spacing: 8) {
            Group {
                if let code = screen.deviceCode {
                    // Fixed-width letters: the code is read off and typed elsewhere.
                    Text(code).font(.system(size: 24, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityLabel(LoginScreen.deviceCodeCodeTitle)
                        .accessibilityValue(code)
                } else {
                    Text(LoginScreen.deviceCodePending).font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(LoginScreen.copyCodeTitle) { if let code = screen.deviceCode { actions.copyCode(code) } }
                .buttonStyle(SheetButtonStyle(compact: true))
                .disabled(screen.deviceCode == nil)
        }
        .padding(.leading, 14)
        .padding(.trailing, 9)
        .frame(height: SheetLook.deviceCodeHeight)
        .background(shape.fill(.primary.opacity(SheetLook.fieldFill)))
        .overlay(shape.strokeBorder(.primary.opacity(SheetLook.fieldOutline), lineWidth: 1))
        Text(LoginScreen.deviceCodeCaution).font(.caption).foregroundStyle(.secondary)
            .padding(.top, 6)
    }

    /// "Copy Link" and "Open Browser", off until the CLI prints its link.
    private var linkButtons: some View {
        HStack(spacing: 10) {
            Button(LoginScreen.copyLinkTitle, action: actions.copyLink)
                .buttonStyle(SheetButtonStyle())
            // Return opens the browser, except in the code field, where
            // it sends the code; before the CLI starts it is the start
            // button's.
            // The accent goes to the next step: before the CLI starts that
            // is "Sign In with Browser" below.
            Button(LoginScreen.openBrowserTitle, action: actions.openBrowser)
                .buttonStyle(SheetButtonStyle(prominent: isRunning))
                .keyboardShortcut(isRunning && !codeFocused ? .defaultAction : nil)
        }
        .disabled(!screen.canUseLink)
    }

    /// The secondary way in for Codex, under the wait or the start button:
    /// the device code from the browser login, the browser from a running
    /// device code. A refused device code offers only the browser.
    @ViewBuilder private var otherWay: some View {
        if screen.hasDeviceCodeOption && !onlyBrowserLeft {
            if screen.method == .deviceCode && isRunning {
                Button(AddAccountSheet.logInTitle, action: actions.start)
                    .buttonStyle(SheetButtonStyle())
                    .padding(.top, 8)
            } else {
                Button(LoginScreen.deviceCodeTitle, action: actions.useDeviceCode)
                    .buttonStyle(SheetButtonStyle())
                    .disabled(!isRunning && !sheet.canLogIn)
                    .padding(.top, 8)
            }
        }
    }
}

extension LoginView {
    /// The view to host and its height: its own height up to `maxHeight`,
    /// past which the whole screen scrolls, down to its last button.
    @MainActor
    static func fitted(_ view: LoginView, maxHeight: CGFloat) -> (view: LoginView, height: CGFloat) {
        var unlimited = view
        unlimited.contentMaxHeight = nil
        let full = PanelMeasure.height(of: unlimited)
        guard full > maxHeight else { return (unlimited, full) }
        var fitted = view
        fitted.contentMaxHeight = maxHeight
        return (fitted, maxHeight)
    }
}

/// A service's logo, tinted like text when it is a template image.
struct ServiceLogo: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
