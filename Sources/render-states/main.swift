import AppKit
import SwiftUI
import UsageCore

/// Draws every state in `RenderState.all` as PNGs, dark and light, offscreen:
/// `swift run render-states <folder> [--language ko|en]`. Korean unless
/// `--language en` is given.
///
/// Panels and their settings screens sit on a fixed backdrop. Glass cannot be
/// drawn offscreen, so they use a flat stand-in except the `pre-26-material`
/// state, which forces the pre-26 material.
/// The menu bar is the app's own title (MenuBarTitle) drawn by AppKit under a
/// dark or light appearance on a flat strip: it shows the colours the title
/// takes, not how a wallpaper behind the real menu bar sets them off.

func exitWithUsage() -> Never {
    FileHandle.standardError.write(Data("usage: render-states <folder> [--language ko|en]\n".utf8))
    exit(2)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var language = AppLanguage.korean
if let flag = arguments.firstIndex(of: "--language") {
    let languages = ["ko": AppLanguage.korean, "en": .english]
    guard flag + 1 < arguments.count, let picked = languages[arguments[flag + 1]] else { exitWithUsage() }
    language = picked
    arguments.removeSubrange(flag...(flag + 1))
}
guard arguments.count == 1, let folder = arguments.first, !folder.hasPrefix("-") else { exitWithUsage() }
// Before anything reads a string: `RenderState.all` and the views' static
// names are built in the language current when they are first read.
AppLanguage.useAtLaunch(language)
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

struct Backdrop: View {
    let scheme: ColorScheme
    var body: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(red: 0.13, green: 0.17, blue: 0.30), Color(red: 0.30, green: 0.16, blue: 0.32)]
                : [Color(red: 0.74, green: 0.83, blue: 0.95), Color(red: 0.95, green: 0.80, blue: 0.86)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }
}

/// One Menu-Bar Item on a flat strip in the menu bar's colour.
struct MenuBarStrip: View {
    let snapshot: Snapshot
    let usageShown: UsageShown
    let updates: UpdateStatus
    let zoom: CGFloat
    let scheme: ColorScheme

    var body: some View {
        Image(nsImage: menuBarStrip(MenuBarContent.of(MenuBarModel(snapshot: snapshot, now: Fixed.now, usageShown: usageShown, updates: updates)), scheme, zoom: zoom))
            .accessibilityLabel(MenuBarAccessibility.label(snapshot: snapshot, now: Fixed.now, usageShown: usageShown, updates: updates))
    }
}

/// What the status item's button holds: the title image, or the app icon alone.
/// Made once per model and drawn under each appearance in turn, as the app
/// keeps one title while the menu bar turns light or dark.
@MainActor
enum MenuBarContent {
    case title(NSImage)
    case appIcon(update: Bool)

    private static var made: [(model: MenuBarModel, content: MenuBarContent)] = []

    static func of(_ model: MenuBarModel) -> MenuBarContent {
        if let content = made.first(where: { $0.model == model })?.content { return content }
        let content: MenuBarContent = model.showsAppIcon ? .appIcon(update: model.showsUpdateBadge) : .title(MenuBarTitle.make(model))
        made.append((model, content))
        return content
    }
}

/// Draws the content at 2x (times `zoom`) under the scheme's appearance, the way the button
/// draws its image in the menu bar's. The app icon is the button's image, which
/// the menu bar tints itself; `MenuBarTitle.tinted` stands in for that here.
@MainActor
func menuBarStrip(_ content: MenuBarContent, _ scheme: ColorScheme, zoom: CGFloat = 1) -> NSImage {
    let padding: CGFloat = 10
    let height: CGFloat = 24
    let width: CGFloat
    switch content {
    case .title(let title): width = ceil(title.size.width)
    case .appIcon: width = 16
    }
    let size = NSSize(width: width + padding * 2, height: height)
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        (scheme == .dark ? NSColor.black : NSColor(srgbRed: 0xE8 / 255, green: 0xE8 / 255, blue: 0xE8 / 255, alpha: 1)).setFill()
        NSRect(origin: .zero, size: size).fill()
        switch content {
        case .title(let title):
            title.draw(in: NSRect(x: padding, y: (height - title.size.height) / 2, width: title.size.width, height: title.size.height))
        case .appIcon(let update):
            if let icon = MenuBarTitle.appIcon(update: update) {
                MenuBarTitle.tinted(icon).draw(in: NSRect(x: padding, y: (height - 16) / 2, width: 16, height: 16))
            }
        }
    }
    let image = NSImage(size: size)
    image.addRepresentation(bitmap)
    return zoom == 1 ? image : enlarged(image, zoom)
}

/// `image` `zoom` times as large with every pixel a square block, so the
/// picture shows the Retina pixels the menu bar gets rather than a sharper drawing.
@MainActor
func enlarged(_ image: NSImage, _ zoom: CGFloat) -> NSImage {
    let size = NSSize(width: image.size.width * zoom, height: image.size.height * zoom)
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let context = NSGraphicsContext(bitmapImageRep: bitmap)
    context?.imageInterpolation = .none
    NSGraphicsContext.current = context
    image.draw(in: NSRect(origin: .zero, size: size))
    let result = NSImage(size: size)
    result.addRepresentation(bitmap)
    return result
}

@MainActor
func picture(_ state: RenderState, _ scheme: ColorScheme) -> AnyView {
    switch state.content {
    case let .panel(snapshot, background, maxHeight, chartUnit, chartHover, display, popover, updates):
        let model = PanelModel(snapshot: snapshot, now: Fixed.now, timeZone: Fixed.timeZone, chartUnit: chartUnit, display: display, updates: updates)
        var view = PanelView(model: model, logo: { BadgeIcon.image(for: $0, badge: $1) }, background: background, isOffscreen: true, openCredits: popover, drawsCreditPopover: true, chartHover: chartHover)
        view.blocksMaxHeight = PanelView.blocksLimit(for: view, maxHeight: maxHeight)
        return AnyView(
            view
                .padding(24)
                .background(Backdrop(scheme: scheme))
        )
    case let .menuBar(snapshots, usageShown, updates, zoom):
        return AnyView(
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(snapshots.enumerated()), id: \.offset) { MenuBarStrip(snapshot: $0.element, usageShown: usageShown, updates: updates, zoom: zoom, scheme: scheme) }
            }
            .padding(24)
            .background(Backdrop(scheme: scheme))
        )
    case .screen:
        return AnyView(EmptyView())
    }
}

/// The settings screens use AppKit controls (switches, text fields, the
/// segmented picker), which ImageRenderer draws as placeholders. These are
/// drawn by a hosting view in a window that is never shown.
@MainActor
func windowPicture(_ state: RenderState, _ scheme: ColorScheme, actions: SettingsActions = SettingsActions()) -> AnyView? {
    guard case let .screen(screen) = state.content else { return nil }
    var background = PanelBackground.glassStandIn
    let logo: (Provider, String?) -> NSImage? = { BadgeIcon.image(for: $0, badge: $1) }
    let title: String
    let content: AnyView
    switch screen {
    case let .settings(model, confirmingMacTotals, confirmingKeyRemoval):
        title = SettingsModel.title
        content = AnyView(SettingsScreenView(model: model, logo: logo, macTotalsConfirming: confirmingMacTotals, keyRemovalConfirming: confirmingKeyRemoval))
    case let .settingsDragging(model, drag, draggingBackground):
        background = draggingBackground
        title = SettingsModel.title
        content = AnyView(SettingsScreenView(model: model, logo: logo, drag: drag))
    case let .account(row):
        title = row.name
        content = AnyView(AccountScreenView(row: row, actions: SettingsActions()))
    case let .accountRemoving(row, confirmation, removing, failure, removingBackground):
        background = removingBackground
        title = row.name
        content = AnyView(AccountScreenView(row: row, actions: SettingsActions(), confirming: confirmation, removing: removing, removalFailure: failure))
    case let .accountRemovalEnded(row, confirmation, ending, endedBackground):
        background = endedBackground
        title = row.name
        content = AnyView(AccountScreenView(row: row, actions: actions, confirming: confirmation, removalEnding: ending))
    case let .addAccountServices(folderRefusal):
        title = SettingsModel.addAccountTitle
        content = AnyView(AddAccountServiceView(folderRefusal: folderRefusal, logo: { BadgeIcon.image(for: $0, badge: nil) }))
    case let .addAccountName(sheet):
        title = AddAccountScreens.nameTitle(sheet.provider)
        content = AnyView(AddAccountNameView(sheet: sheet))
    case let .login(screen, sheet):
        // No header: the login screen has only its X.
        return AnyView(
            LoginView(screen: screen, sheet: sheet, logo: { BadgeIcon.image(for: $0, badge: nil) })
                .modifier(PanelBackgroundModifier(background: background))
                .padding(24)
                .background(Backdrop(scheme: scheme))
        )
    }
    let page = SubscreenView(title: title, content: content)
    if scheme == .dark { checkFitted(page, state.fileStem) }
    return AnyView(
        page
            .modifier(PanelBackgroundModifier(background: background))
            .padding(24)
            .background(Backdrop(scheme: scheme))
    )
}

@MainActor
func renderWindow(_ view: AnyView, _ scheme: ColorScheme, to path: String) throws {
    try drawWindow(view, scheme) { _, bitmap in
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: URL(fileURLWithPath: path))
    }
}

/// Draws `view` as `renderWindow` saves it and hands over the hosting view,
/// still in its window, with the drawing, for checks that measure the picture.
@MainActor
func drawWindow<T>(_ view: AnyView, _ scheme: ColorScheme, _ body: (NSHostingView<AnyView>, NSBitmapImageRep) throws -> T) throws -> T {
    let hosting = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, scheme)))
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.backgroundColor = .windowBackgroundColor
    window.contentView = hosting
    // Laid out once and measured again, as the panel measures a screen
    // (`PanelMeasure`).
    hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
    hosting.layoutSubtreeIfNeeded()
    let size = hosting.fittingSize
    window.setContentSize(size)
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
    bitmap.size = size
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    defer { window.contentView = nil }
    return try body(hosting, bitmap)
}

/// Screens whose height `SubscreenView.fitted` gives otherwise than a window
/// lays them out. The panel takes its window's height from `fitted`, so a
/// screen measured taller than it lays out shows blank room under its last
/// group.
nonisolated(unsafe) var fitMismatches: [String] = []

@MainActor
func checkFitted(_ page: SubscreenView, _ name: String) {
    let fitted = SubscreenView.fitted(page, maxHeight: .greatestFiniteMagnitude).height
    // The panel's own way: a window `fitted` tall holding the screen.
    let hosting = NSHostingView(rootView: page)
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: fitted)
    hosting.layoutSubtreeIfNeeded()
    let laidOut = hosting.fittingSize.height
    if abs(fitted - laidOut) > 0.5 { fitMismatches.append("\(name): fitted \(fitted), window \(laidOut)") }
}

/// An empty panel's "Open Settings" is an AppKit button, which ImageRenderer draws
/// as a placeholder; such a panel is drawn in a window like the settings screens.
@MainActor
func hasEmptyAction(_ state: RenderState) -> Bool {
    guard case let .panel(snapshot, _, _, chartUnit, _, display, _, _) = state.content else { return false }
    return PanelModel(snapshot: snapshot, now: Fixed.now, timeZone: Fixed.timeZone, chartUnit: chartUnit, display: display).emptyAction != nil
}

@MainActor
func render(_ state: RenderState, _ scheme: ColorScheme, to path: String) throws {
    if let view = windowPicture(state, scheme) { return try renderWindow(view, scheme, to: path) }
    if hasEmptyAction(state) { return try renderWindow(picture(state, scheme), scheme, to: path) }
    let renderer = ImageRenderer(content: picture(state, scheme).environment(\.colorScheme, scheme))
    renderer.scale = 2
    guard let image = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try png.write(to: URL(fileURLWithPath: path))
}

/// Each Account Badge alone at every pixel size it is drawn at (16, 32 and
/// 64 pixels), for checking where the letter sits in its circle.
@MainActor
func renderBadges(to folder: String) throws {
    let badges = (folder as NSString).appendingPathComponent("badges")
    try FileManager.default.createDirectory(atPath: badges, withIntermediateDirectories: true)
    for provider in [Provider.claude, .codex] {
        for letter in ["S", "W", "2", "가"] {
            guard let image = BadgeIcon.image(for: provider, badge: letter) else { continue }
            for case let bitmap as NSBitmapImageRep in image.representations {
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                let path = (badges as NSString).appendingPathComponent("\(provider.rawValue)-\(letter)-\(bitmap.pixelsWide)px.png")
                try png.write(to: URL(fileURLWithPath: path))
                print(path)
            }
        }
    }
}

try MainActor.assumeIsolated {
    for state in RenderState.all {
        for (scheme, suffix) in [(ColorScheme.dark, "dark"), (.light, "light")] {
            let path = (folder as NSString).appendingPathComponent(state.fileStem + "-" + suffix + ".png")
            try render(state, scheme, to: path)
            print(path)
        }
    }
    try renderBadges(to: folder)
}

/// What a measuring copy of a screen must not do, and the login screen that
/// must scroll to its last button under a low cap.
nonisolated(unsafe) var measureFailures: [String] = []

/// `PanelView.fitted` lays copies of the usage screen out on a window of its
/// own. A copy's Reset Credit chip must not report itself as the chip on
/// screen, or the popover points at a view that is gone.
@MainActor
func checkMeasureReports() {
    guard let snapshot = RenderState.all.lazy.compactMap({ state -> Snapshot? in
        guard case let .panel(snapshot, _, _, _, _, _, _, _) = state.content,
              PanelModel(snapshot: snapshot, now: Fixed.now, timeZone: Fixed.timeZone).accounts.contains(where: { $0.resetCreditLine != nil }) else { return nil }
        return snapshot
    }).first else { return measureFailures.append("no panel state with a Reset Credit chip") }
    var reports = 0
    let model = PanelModel(snapshot: snapshot, now: Fixed.now, timeZone: Fixed.timeZone)
    let view = PanelView(model: model, logo: { BadgeIcon.image(for: $0, badge: $1) }, background: .none, onCreditAnchor: { _, _ in reports += 1 })
    for cap in [CGFloat.greatestFiniteMagnitude, 120] { _ = PanelView.fitted(view, maxHeight: cap) }
    if reports != 0 { measureFailures.append("measuring the usage screen reported \(reports) chip anchors") }
}

/// Codex's timed-out device code screen under a 360pt cap: the panel is the
/// cap tall and its scroll view holds the whole screen, "Sign In with Device Code" included.
@MainActor
func checkLowLogin() {
    guard let state = RenderState.all.first(where: { $0.slug == "login-codex-device-timed-out" }),
          case let .screen(.login(screen, sheet)) = state.content else {
        return measureFailures.append("no login-codex-device-timed-out state")
    }
    let view = LoginView(screen: screen, sheet: sheet, logo: { BadgeIcon.image(for: $0, badge: nil) })
    let full = LoginView.fitted(view, maxHeight: .greatestFiniteMagnitude).height
    let cap: CGFloat = 360
    let (fitted, height) = LoginView.fitted(view, maxHeight: cap)
    let hosting = NSHostingView(rootView: fitted)
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    hosting.frame = NSRect(x: 0, y: 0, width: PanelView.width, height: height)
    hosting.layoutSubtreeIfNeeded()
    func scrollViews(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }
    let document = scrollViews(hosting).first?.documentView?.frame.height ?? 0
    if full <= cap || height != cap || document < full - 0.5 {
        measureFailures.append("login at \(cap)pt: full \(full), fitted \(height), scrollable \(document)")
    }
    window.contentView = nil
}

MainActor.assumeIsolated {
    checkMeasureReports()
    checkLowLogin()
    checkLoginCodeFieldAcrossCap()
    checkDestructiveLabel()
    checkMeasuringSpinner()
    checkCardEscape()
    checkCardReturn()
    checkRemovingCardKeys()
    checkClearingSheetKeys()
    checkSignOutFailedCardKeys()
    checkRemoveWithoutSignOutLabel()
    checkSignedOutNotMovedCardKeys()
    checkKeyLoss()
    checkKeyLossAroundPress()
    checkKeyLossPressWait()
    checkLoginEndOpens()
    checkLoginEndKeepsOpen()
    checkLoginEndDropsKeys()
}

if !fitMismatches.isEmpty {
    FileHandle.standardError.write(Data(("fitted height differs from the window's layout:\n" + fitMismatches.joined(separator: "\n") + "\n").utf8))
    exit(1)
}
if !measureFailures.isEmpty {
    FileHandle.standardError.write(Data((measureFailures.joined(separator: "\n") + "\n").utf8))
    exit(1)
}
