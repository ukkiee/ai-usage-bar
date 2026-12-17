import AppKit
import SwiftUI
import UsageCore

/// What sits behind the panel's content.
enum PanelBackground {
    /// Glass on macOS 26 and later, the system's translucent material below.
    case automatic
    /// The pre-26 material, forced (render-states draws it on any system).
    case material
    /// A flat translucent fill for offscreen pictures: ImageRenderer draws
    /// nothing at all for a glass effect.
    case glassStandIn
    /// None of its own: the screen sits in `PanelRoot`, which draws one
    /// background behind every screen.
    case none
}

/// The Usage Panel's frame: the screen shown on one background.
/// A deeper screen slides in from the right and a move back slides the old
/// one out to the right, in 0.25 s; with the system's Reduce Motion on they
/// fade instead. The window is sized by `PanelController`, top edge fixed.
///
/// The content and its background are drawn at `height` from the window's
/// top whatever the window's height: a window shorter than the content clips
/// its bottom, a taller one leaves clear room below. NSHostingView centres a
/// root taller than itself, which would push everything up by half the
/// overflow, so the outer frame never grows past the window.
struct PanelRoot: View {
    /// As long as the hold (`PanelSlideHold`): the window takes the next
    /// screen's height only once the leaving one is out.
    static let transitionDuration = PanelSlideHold.duration
    /// Fast from the first frame and slowing to a stop, so the screen moves
    /// as soon as it is clicked. A timing curve, not a spring: it ends at
    /// `transitionDuration`, when the hold lets the window go.
    static let slideCurve = Animation.easeOut(duration: transitionDuration)

    let screen: PanelScreen
    /// `PanelNavigation.isForward`. The leaving screen takes the transition
    /// it had when it was last drawn, so the controller draws the new
    /// direction on the old screen before it changes the screen.
    let isForward: Bool
    let page: AnyView
    /// The shown screen's height; nil lets the page take its own.
    var height: CGFloat?
    var background: PanelBackground = .automatic
    var reduceMotion = false
    /// Whether a change of `screen` slides (and `height` follows) or shows
    /// at once. Only a move between screens on an open panel animates: an
    /// open that lands on another screen than the one closed must not slide.
    var animatesScreen = false
    /// The page is a screen moved away from that a slide still draws. It
    /// looks as it did but takes no clicks, and `UsagePanel` gives it no
    /// keys. Set inside the screen's identity, so the page sliding out keeps
    /// it after the next screen goes on.
    var leaving = false

    var body: some View {
        ZStack(alignment: .top) {
            page
                .environment(\.panelPageLeaving, leaving)
                .allowsHitTesting(!leaving)
                .accessibilityHidden(leaving)
                .id(screen)
                .transition(transition)
        }
        .frame(width: PanelView.width, height: height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .modifier(PanelBackgroundModifier(background: background))
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .animation(animatesScreen ? Self.slideCurve : nil, value: screen)
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: isForward ? .trailing : .leading),
            removal: .move(edge: isForward ? .leading : .trailing)
        )
    }
}

private struct PanelPageLeavingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `PanelRoot.leaving`: a page sliding out keeps what it shows, so its
    /// own timers must not tidy it away meanwhile.
    var panelPageLeaving: Bool {
        get { self[PanelPageLeavingKey.self] }
        set { self[PanelPageLeavingKey.self] = newValue }
    }
}

/// The Usage Panel, drawn from `PanelModel` alone. It computes nothing.
struct PanelView: View {
    static let width: CGFloat = 380
    static let padding: CGFloat = 16

    let model: PanelModel
    /// The logo with its Account Badge, as the menu bar draws it.
    let logo: (Provider, String?) -> NSImage?
    var background: PanelBackground = .automatic
    /// Past this height the Account blocks scroll; nil lets them take what they
    /// need. `PanelView.blocksLimit` works it out from the panel's height cap.
    var blocksMaxHeight: CGFloat?
    /// ImageRenderer draws a ScrollView's content as nothing, so offscreen
    /// pictures clip the blocks and mark the scroller instead.
    var isOffscreen = false
    var onRefresh: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var onQuit: () -> Void = {}
    /// A button on an update line.
    var onUpdatePress: (PanelUpdateLine.Press) -> Void = { _ in }
    var onPickChartUnit: (ChartUnit) -> Void = { _ in }
    /// "Sign In Again" on an Account's warning line, by id.
    var onRelogin: (String) -> Void = { _ in }
    /// The Account whose Reset Credit popover is up.
    var openCredits: String?
    /// A Reset Credit chip pressed, by Account id.
    var onToggleCredits: (String) -> Void = { _ in }
    /// Each chip's view on screen, by Account id, for its popover to point at.
    var onCreditAnchor: ((String, NSView) -> Void)?
    /// render-states only: the open popover drawn inside the panel over its chip.
    var drawsCreditPopover = false
    /// A chart bar drawn as hovered (render-states only).
    var chartHover: String?

    @SwiftUI.Environment(\.panelMeasuring) private var measuring

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let limit = blocksMaxHeight {
                if measuring {
                    // The frame alone sets the height, so a copy laid out to
                    // be measured skips the blocks' layout.
                    Color.clear.frame(height: limit)
                } else if isOffscreen {
                    blocks
                        .frame(height: limit, alignment: .top)
                        .clipped()
                        .overlay(alignment: .topTrailing) {
                            Capsule().fill(PanelFill(0.35)).frame(width: 5, height: limit * 0.4).offset(x: 10)
                        }
                } else {
                    // The scroll view clips at its bounds, and a Reset Credit
                    // chip's capsule reaches past the column's right edge into
                    // the margin; the scroll view spans that reach too.
                    ScrollView(.vertical) { blocks.padding(.trailing, ResetCreditChipView.padding) }
                        .padding(.trailing, -ResetCreditChipView.padding)
                        .frame(height: limit)
                }
            } else {
                blocks
            }
            if !model.updateLines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.updateLines) { UpdateLineView(line: $0, onPress: onUpdatePress) }
                }
            }
            Divider().opacity(0.5)
            PanelFooterView(footer: model.footer, onRefresh: onRefresh, onOpenSettings: onOpenSettings, onQuit: onQuit)
        }
        .padding(Self.padding)
        .frame(width: Self.width, alignment: .topLeading)
        .modifier(PanelBackgroundModifier(background: background))
    }

    @ViewBuilder private var blocks: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let message = model.emptyMessage {
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
                if let action = model.emptyAction {
                    Button(action, action: onOpenSettings)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.bottom, 12)
                }
            }
            let leftColumn = AccountHeadMetrics.leftColumn(for: model.accounts, hasLogo: { logo($0.provider, $0.badge) != nil })
            ForEach(model.accounts) { account in
                AccountBlockView(
                    account: account, logo: logo(account.provider, account.badge), leftColumn: leftColumn, onRelogin: onRelogin,
                    creditsOpen: openCredits == account.id,
                    onToggleCredits: { onToggleCredits(account.id) },
                    onCreditAnchor: onCreditAnchor.map { report in { report(account.id, $0) } },
                    drawsCreditPopover: drawsCreditPopover
                )
            }
            // Scrolls with the blocks, so a long list of Accounts keeps its room.
            TokenSectionView(model: model, onPickChartUnit: onPickChartUnit, chartHover: chartHover)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension PanelView {
    /// The height left for the Account blocks when the whole panel may be at
    /// most `maxHeight` tall, or nil when everything fits.
    @MainActor
    static func blocksLimit(for view: PanelView, maxHeight: CGFloat) -> CGFloat? {
        fit(view, maxHeight: maxHeight).limit
    }

    /// The view to host and the panel's size for it: the fixed width, and as
    /// tall as the content up to `maxHeight`, past which the Account blocks
    /// scroll.
    @MainActor
    static func fitted(_ view: PanelView, maxHeight: CGFloat) -> (view: PanelView, size: NSSize) {
        fitted(view, as: fit(view, maxHeight: maxHeight))
    }

    /// `view` as `fit` lays it out: the fit `fit(_:maxHeight:)` gave a view
    /// made from the same values (`PanelFits`).
    static func fitted(_ view: PanelView, as fit: PanelPageFit) -> (view: PanelView, size: NSSize) {
        var fitted = view
        fitted.blocksMaxHeight = fit.limit
        return (fitted, NSSize(width: width, height: fit.height))
    }

    /// The whole content is measured once. Only when it runs past
    /// `maxHeight` is the rest measured again, with the blocks at a height
    /// of 0 (which a measuring copy does not lay out, `panelMeasuring`); the
    /// blocks then take what is left, so the panel is `maxHeight` tall
    /// without measuring it a third time.
    @MainActor
    static func fit(_ view: PanelView, maxHeight: CGFloat) -> PanelPageFit {
        var unlimited = view
        unlimited.blocksMaxHeight = nil
        let full = fittingHeight(of: unlimited)
        guard full > maxHeight else { return (nil, full) }
        var empty = view
        empty.blocksMaxHeight = 0
        return (max(0, maxHeight - fittingHeight(of: empty)), maxHeight)
    }

    /// Measured on a hosting view of its own with the default sizing options.
    /// The panel's hosting view has none, so that the app and not SwiftUI sizes
    /// the window, and such a view reports a fitting size of zero.
    @MainActor
    static func fittingHeight(of view: PanelView) -> CGFloat {
        PanelMeasure.height(of: view)
    }
}

/// A page's height on the panel, and the height past which its scrolling part
/// scrolls: nil when the page fits whole.
typealias PanelPageFit = (limit: CGFloat?, height: CGFloat)

/// A screen's height as the panel's window lays it out. Until a hosting view
/// has been laid out on a window it sizes AppKit controls at their regular
/// size (a mini switch comes out 7pt taller), so its first fitting height
/// runs past what the window then draws, and the panel would show that much
/// blank room under the last group. The view is laid out once at that first
/// height on a window and measured again.
///
/// Being on a window, the copy would start what a screen starts as it goes
/// on screen (a chip reporting its place, the refresh symbol turning); it is
/// laid out with `panelMeasuring` set, and those stay off.
@MainActor
enum PanelMeasure {
    private static let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)

    static func height(of view: some View) -> CGFloat {
        let hosting = NSHostingView(rootView: view.environment(\.panelMeasuring, true))
        window.contentView = hosting
        defer { window.contentView = nil }
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.height
    }
}

extension EnvironmentValues {
    /// The panel's background, for a surface inside it (the "Remove Account" card)
    /// to be drawn on the same material.
    @Entry var panelBackground: PanelBackground = .automatic
    /// The view is a copy `PanelMeasure` lays out only to measure: it must
    /// not start anything or report itself to the app.
    @Entry var panelMeasuring = false
    /// The view sits on glass where `PanelFill` draws a fixed colour.
    @Entry var panelFillFixed = false
}

/// The panel's surface; also the floating card's, at its own corner radius.
struct PanelBackgroundModifier: ViewModifier {
    let background: PanelBackground
    var cornerRadius: CGFloat = 20
    @SwiftUI.Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        // A screen drawn with no background of its own keeps its frame's.
        if background == .none {
            content
        } else {
            surface(content
                .environment(\.panelBackground, background)
                .environment(\.panelFillFixed, PanelFill.isFixed(on: background)))
        }
    }

    @ViewBuilder private func surface(_ content: some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        switch background {
        case .automatic:
            if #available(macOS 26, *) {
                content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            } else {
                content.background(.regularMaterial, in: shape)
            }
        case .material:
            content.background(.regularMaterial, in: shape)
        case .glassStandIn:
            content.background(scheme == .dark ? Color(white: 0.11).opacity(0.9) : Color(white: 0.97).opacity(0.9), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        case .none:
            content
        }
    }
}

/// A fill of `.primary` at `opacity` on the panel's surface: a card, a chip,
/// a gauge's track. Strokes and text keep `.primary`.
///
/// On Liquid Glass SwiftUI draws a shape filled with a hierarchical style
/// far fainter than its opacity: as a fixed white at 0.17 of it in Dark
/// Mode and a fixed black at 0.20 in Light Mode, whatever lies behind the
/// glass (measured on macOS 26.5). Strokes, text and fixed colours keep
/// their opacity. macOS 26 does not hold that treatment in every frame: on
/// an Intel iMac (26.7) each such fill drew at its full opacity while the
/// panel faded in or out, so the cards, chips and tracks flashed grey. On
/// that glass the fill is the fixed colour it shows at rest, which draws
/// the same in every frame.
///
/// Everywhere else the fill stays the hierarchical style, drawn as before:
/// macOS 27's glass has not flashed, and the material, the stand-in,
/// Reduce Transparency and Increase Contrast were not measured.
struct PanelFill: ShapeStyle {
    static let darkScale = 0.17
    static let lightScale = 0.20

    let opacity: Double

    init(_ opacity: Double) {
        self.opacity = opacity
    }

    static func isFixed(on background: PanelBackground) -> Bool {
        guard background == .automatic else { return false }
        if #available(macOS 27, *) { return false }
        if #available(macOS 26, *) { return true }
        return false
    }

    func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        guard environment.panelFillFixed, !environment.accessibilityReduceTransparency,
              environment.colorSchemeContrast == .standard else {
            return AnyShapeStyle(.primary.opacity(opacity))
        }
        let dark = environment.colorScheme == .dark
        return AnyShapeStyle(Color(white: dark ? 1 : 0).opacity(opacity * (dark ? Self.darkScale : Self.lightScale)))
    }
}

/// Measures in the fonts the head and the Window rows draw in, for
/// `AccountHeadGrid` to lay out the two columns.
@MainActor
private enum AccountHeadMetrics {
    static let nameFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let emailFont = NSFont.systemFont(ofSize: 10.5)
    static let nameEmailSpacing: CGFloat = 3

    /// The logo's side for a head with or without its email line.
    static func logoSide(hasEmail: Bool) -> CGFloat {
        let layout = NSLayoutManager()
        return ceil(AccountHeadGrid.logoSide(
            nameLine: layout.defaultLineHeight(for: nameFont),
            emailLine: hasEmail ? layout.defaultLineHeight(for: emailFont) : nil,
            nameEmailSpacing: nameEmailSpacing
        ))
    }

    /// One left column for every block shown. Its limit takes the widest
    /// percent and reset columns of any block, so no bar goes under
    /// `AccountHeadGrid.shortestTrack` in any of them.
    static func leftColumn(for accounts: [PanelAccount], hasLogo: (PanelAccount) -> Bool) -> CGFloat {
        let blocks = accounts.map { account in
            AccountHeadGrid.Block(
                logo: hasLogo(account) ? logoSide(hasEmail: account.email != nil) : 0,
                windowNames: account.windows.map { WindowRowView.nameWidth($0.name) }
            )
        }
        let rows = accounts.flatMap(\.windows)
        let limit = AccountHeadGrid.leftColumnLimit(
            rowWidth: PanelView.width - 2 * PanelView.padding,
            percentColumn: rows.contains(where: \.showsShareUsed) ? WindowRowView.usedPercentColumn : WindowRowView.leftPercentColumn,
            resetColumn: WindowRowView.resetColumn(for: rows)
        )
        return AccountHeadGrid.leftColumn(blocks, limit: limit)
    }
}

private struct AccountBlockView: View {
    let account: PanelAccount
    let logo: NSImage?
    /// The logo and Window names' column, shared by every block shown.
    var leftColumn: CGFloat = 0
    var onRelogin: (String) -> Void = { _ in }
    var creditsOpen = false
    var onToggleCredits: () -> Void = {}
    var onCreditAnchor: ((NSView) -> Void)?
    var drawsCreditPopover = false
    @SwiftUI.Environment(\.colorScheme) private var scheme

    nonisolated static let tailInset: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            head
            let resetColumn = WindowRowView.resetColumn(for: account.windows)
            ForEach(account.windows) { WindowRowView(row: $0, nameColumn: leftColumn, resetColumn: resetColumn) }
            if let line = account.resetCreditLine {
                ResetCreditLineView(line: line, isOpen: creditsOpen, onToggle: onToggleCredits, onAnchor: onCreditAnchor)
                    .overlay(alignment: .bottomTrailing) {
                        // The bubble's bottom sits over the chip's top and its
                        // tail over the chip's middle, the chip being at the
                        // line's right end.
                        if drawsCreditPopover, creditsOpen, line.canExpand {
                            ResetCreditPopoverStandIn(line: line, tailInset: Self.tailInset)
                                .fixedSize()
                                .padding(.bottom, ResetCreditChipView.height + ResetCreditPopoverStandIn.tail + 2)
                                .offset(x: Self.tailInset - ResetCreditChipView.width(line.chipText) / 2 + ResetCreditChipView.trailingOutset(line))
                        }
                    }
                    .zIndex(1)
            }
            if let loading = account.loadingText {
                Text(loading).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            if let warning = account.warning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color(rgb: Palette.warning(scheme.appearance)))
                        .accessibilityHidden(true)
                    Text(warning.text).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let relogin = warning.relogin {
                        // Drawn by hand rather than as an AppKit button, which
                        // ImageRenderer leaves blank (render-states).
                        Button { onRelogin(account.id) } label: {
                            Text(relogin).font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(PanelFill(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(warning.reloginName ?? relogin)
                    }
                }
                .font(.system(size: 11.5))
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var head: some View {
        // The plan chip's middle meets the name line's, with or without the
        // email line under it.
        HStack(alignment: .nameLine, spacing: 8) {
            // Centred on the name and email lines: the logo is a little
            // shorter than them, so the room it leaves splits above and below
            // it rather than gathering beside the email. Without an email
            // both are one line tall.
            HStack(alignment: .center, spacing: AccountHeadGrid.gap) {
                let side = AccountHeadMetrics.logoSide(hasEmail: account.email != nil)
                Group {
                    if let logo {
                        Image(nsImage: logo).resizable().interpolation(.high).renderingMode(.template)
                            .frame(width: side, height: side)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: leftColumn, alignment: .leading)
                // Spacing sits only between shown children, so no email leaves no gap.
                VStack(alignment: .leading, spacing: AccountHeadMetrics.nameEmailSpacing) {
                    Text(account.name).font(Font(AccountHeadMetrics.nameFont))
                        .lineLimit(1).truncationMode(.middle)
                        .alignmentGuide(.nameLine) { $0[VerticalAlignment.center] }
                    if let email = account.email {
                        Text(email).font(Font(AccountHeadMetrics.emailFont)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
            }
            Spacer(minLength: 8)
            if let plan = account.plan, !plan.isEmpty {
                PlanChip(plan: plan)
                    .alignmentGuide(.nameLine) { $0[VerticalAlignment.center] }
            }
        }
    }
}

private extension VerticalAlignment {
    /// The middle of an Account head's name line.
    enum NameLine: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    static let nameLine = VerticalAlignment(NameLine.self)
}

/// The plan ("Pro 100") at the right of an Account's head. The panel behind it
/// is translucent, so a faint fill alone would vanish into it: the outline carries
/// the contrast with the panel (3:1 or more, dark and light, measured on the
/// render-states pictures) and the text the contrast with the chip's own fill
/// (4.5:1 or more). Anywhere else that shows an Account's plan uses this too.
struct PlanChip: View {
    static let fillOpacity: Double = 0.10
    static let outlineOpacity: Double = 0.6

    let plan: String

    var body: some View {
        Text(plan).font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(PanelFill(Self.fillOpacity), in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(Self.outlineOpacity), lineWidth: 1))
    }
}

/// The reset text always shows whole: it takes its own width first, and the
/// bar gives up width for it (down to `shortestTrack`), as "in 23h 59m"
/// beside "28% used" needs. An Account's rows share one reset column, the
/// widest of their texts, so their bars and numbers stay lined up.
private struct WindowRowView: View {
    static let track: CGFloat = 104
    static let fontSize: CGFloat = 12.5
    static let leftPercentColumn: CGFloat = 46
    static let usedPercentColumn: CGFloat = 76

    let row: PanelWindowRow
    /// The left column of `AccountHeadGrid`: the name sits in it and the bar
    /// starts where the head's name does. A name wider than it goes on its own
    /// line above the row, from the column's left edge (`AccountHeadGrid.hasOwnLine`).
    var nameColumn: CGFloat = 46
    var resetColumn: CGFloat = 0

    /// A Window name's width in the font the row draws it in.
    static func nameWidth(_ name: String) -> Double {
        ceil((name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width)
    }

    /// Measured with the font the row draws its reset text in. Should it come
    /// out a little narrow, the text still shows whole (`fixedSize`) and only
    /// that row's numbers move.
    static func resetColumn(for rows: [PanelWindowRow]) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        return rows.map { ceil(($0.resetText as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
    }
    @SwiftUI.Environment(\.colorScheme) private var scheme

    var body: some View {
        let ownLine = AccountHeadGrid.hasOwnLine(nameWidth: Self.nameWidth(row.name), leftColumn: Double(nameColumn))
        VStack(alignment: .leading, spacing: 3) {
            if ownLine {
                Text(row.name).lineLimit(1).truncationMode(.tail)
            }
            HStack(spacing: AccountHeadGrid.gap) {
                if ownLine {
                    Color.clear.frame(width: nameColumn, height: 1)
                } else {
                    Text(row.name).lineLimit(1).truncationMode(.tail).frame(width: nameColumn, alignment: .leading)
                }
                rowParts
            }
        }
        .font(.system(size: Self.fontSize))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }

    /// The bar, percent, spacer and reset text, laid out in the row's HStack.
    @ViewBuilder private var rowParts: some View {
        GeometryReader { track in
            ZStack(alignment: .leading) {
                Capsule().fill(PanelFill(0.12))
                Capsule().fill(barColor).frame(width: CGFloat(row.barLength(track: Double(track.size.width))))
            }
        }
        .frame(minWidth: AccountHeadGrid.shortestTrack, maxWidth: Self.track)
        .frame(height: 6)
        // Ahead of the spacer, so the bar is full length whenever the reset text leaves room.
        .layoutPriority(1)
        Text(row.percentText).monospacedDigit().fontWeight(.medium)
            .foregroundStyle(textColor)
            .lineLimit(1)
            .frame(width: row.showsShareUsed ? Self.usedPercentColumn : Self.leftPercentColumn, alignment: .trailing)
        Spacer(minLength: AccountHeadGrid.resetSpacer)
        Text(row.resetText).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            .fixedSize()
            .frame(minWidth: resetColumn, alignment: .trailing)
    }

    private var textColor: Color {
        switch row.tone {
        case .level(let level): Color(rgb: Palette.text(level, scheme.appearance))
        case .stale, .neutral: Color(rgb: Palette.staleText(scheme.appearance))
        }
    }

    private var barColor: Color {
        switch row.tone {
        case .level(let level): Color(rgb: Palette.bar(level, scheme.appearance))
        case .stale, .neutral: Color(rgb: Palette.staleText(scheme.appearance)).opacity(0.7)
        }
    }
}

/// A new version, an install's progress, or why one did not happen: small and
/// quiet, as an Account's warning line is, with its buttons drawn by hand
/// (ImageRenderer leaves an AppKit button blank).
private struct UpdateLineView: View {
    let line: PanelUpdateLine
    let onPress: (PanelUpdateLine.Press) -> Void
    @SwiftUI.Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if line.showsIcon { icon }
            if let text = line.text {
                Text(text).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            ForEach(line.buttons) { button in
                Button { onPress(button.press) } label: {
                    Text(button.title).font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(PanelFill(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(button.name)
            }
        }
        .font(.system(size: 11.5))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var icon: some View {
        switch line.id {
        case .notice:
            Image(systemName: "arrow.down.circle").foregroundStyle(.secondary).accessibilityHidden(true)
        case .progress:
            SpinningSymbol(name: "arrow.triangle.2.circlepath", isSpinning: true).foregroundStyle(.secondary).accessibilityHidden(true)
        case .problem:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color(rgb: Palette.warning(scheme.appearance)))
                .accessibilityHidden(true)
        }
    }
}

private struct PanelFooterView: View {
    let footer: PanelFooter
    let onRefresh: () -> Void
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text(footer.status).foregroundStyle(.secondary)
            Spacer()
            Button(action: onRefresh) {
                SpinningSymbol(name: "arrow.clockwise", isSpinning: footer.isRefreshing)
            }
            .accessibilityLabel(PanelFooter.refreshName)
            .help(PanelFooter.refreshName + " (⌘R)")
            Button(action: onOpenSettings) { Image(systemName: "gearshape") }
                .accessibilityLabel(PanelFooter.settingsName)
                .help(PanelFooter.settingsName + " (⌘,)")
            Button(action: onQuit) { Image(systemName: "power") }
                .accessibilityLabel(PanelFooter.quitName)
                .help(PanelFooter.quitName + " (⌘Q)")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
    }
}

/// Turns for as long as a refresh runs, and rests upright otherwise.
private struct SpinningSymbol: View {
    let name: String
    let isSpinning: Bool
    @State private var angle: Double = 0
    @SwiftUI.Environment(\.panelMeasuring) private var measuring

    var body: some View {
        Image(systemName: name)
            .rotationEffect(.degrees(angle))
            .onAppear { if !measuring { spin(isSpinning) } }
            .onChange(of: isSpinning) { _, spinning in if !measuring { spin(spinning) } }
    }

    private func spin(_ spinning: Bool) {
        if spinning {
            withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { angle = 360 }
        } else {
            withAnimation(.default) { angle = 0 }
        }
    }
}

extension ColorScheme {
    var appearance: Appearance { self == .dark ? .dark : .light }
}

extension Color {
    init(rgb: RGB) {
        self.init(.sRGB, red: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255, opacity: 1)
    }
}
