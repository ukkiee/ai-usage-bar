import AppKit
import SwiftUI
import UsageCore

/// A screen past the usage screen: "‹" back and the title on top, the content
/// under it. The panel's frame (`PanelRoot`) draws the background.
struct SubscreenView: View {
    static var backName: String { localized("뒤로", en: "Back") }

    let title: String
    let content: AnyView
    var onBack: () -> Void = {}
    /// Past this height the content scrolls; nil lets it take what it needs.
    /// `SubscreenView.fitted` works it out from the panel's height cap.
    var contentMaxHeight: CGFloat?
    /// A card is up (`SubscreenOverlay`): the screen under it is off, so no
    /// key (Tab among them) reaches its fields and buttons.
    @State private var cardUp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The header's room; the header itself is drawn over it once the
            // content has said whether it shows its own title.
            Color.clear.frame(height: RoundIconButton.side)
                .accessibilityHidden(true)
            if let limit = contentMaxHeight {
                ScrollView(.vertical) { content }.frame(height: limit)
            } else {
                content
            }
        }
        .overlayPreferenceValue(SubscreenOwnsTitle.self, alignment: .topLeading) { ownsTitle in
            header(showsTitle: !ownsTitle)
                .accessibilitySortPriority(1)
        }
        .accessibilityElement(children: .contain)
        .disabled(cardUp)
        .environment(\.subscreenCardUp, cardUp)
        .onPreferenceChange(SubscreenCardUp.self) { up in
            MainActor.assumeIsolated { cardUp = up }
        }
        .padding(16)
        .frame(width: PanelView.width, alignment: .topLeading)
        // Outside `disabled`: the card itself stays on.
        .overlayPreferenceValue(SubscreenOverlay.self) { card in
            if let card { SubscreenCardLayer(card: card) }
        }
    }

    private func header(showsTitle: Bool) -> some View {
        HStack(spacing: 8) {
            RoundIconButton(systemName: "chevron.left", name: Self.backName, action: onBack)
            if showsTitle {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Set by a screen that draws its own title (the add-account screens, with
/// their logo and the line under the title), so the header shows only "‹".
struct SubscreenOwnsTitle: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// A card a screen floats over the middle of the whole panel, past its
/// scrolling, with the screen dimmed behind it (the "Remove Account" confirmation).
struct SubscreenCard {
    let view: AnyView
    /// What Esc and Return do while the card is up: the card's own cancel.
    let cancel: () -> Void
}

struct SubscreenOverlay: PreferenceKey {
    static var defaultValue: SubscreenCard? { nil }
    static func reduce(value: inout SubscreenCard?, nextValue: () -> SubscreenCard?) {
        value = value ?? nextValue()
    }
}

/// Whether a card is up; set together with `SubscreenOverlay` by
/// `subscreenCard`, as the card itself cannot be compared.
private struct SubscreenCardUp: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension EnvironmentValues {
    /// Whether the screen is off under a card. A screen gives focus back
    /// once this is false: until then its controls take none.
    @Entry var subscreenCardUp = false
}

extension View {
    /// Floats `card` over the whole screen and turns the screen under it off.
    func subscreenCard(_ card: SubscreenCard?) -> some View {
        preference(key: SubscreenOverlay.self, value: card)
            .preference(key: SubscreenCardUp.self, value: card != nil)
    }
}

/// The dimmed screen and the card centred on it. The dimming takes the
/// clicks meant for the screen behind, which stays put until the card goes.
private struct SubscreenCardLayer: View {
    static let inset: CGFloat = 20
    static let cornerRadius: CGFloat = 16

    let card: SubscreenCard
    @SwiftUI.Environment(\.colorScheme) private var scheme
    @SwiftUI.Environment(\.panelPageLeaving) private var pageLeaving
    @SwiftUI.Environment(\.panelMeasuring) private var measuring
    @State private var keys = CardKeys()

    var body: some View {
        ZStack {
            // The panel's own corner radius, so the dimming keeps its shape.
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.black.opacity(scheme == .dark ? 0.32 : 0.22))
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)
            card.view
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(FloatingCardSurface(cornerRadius: Self.cornerRadius))
                .padding(.horizontal, Self.inset)
                .accessibilityAddTraits(.isModal)
        }
        .onAppear {
            keys.cancel = card.cancel
            // A copy laid out only to be measured never takes keys.
            if !measuring { keys.start() }
        }
        .onDisappear { keys.stop() }
        .onChange(of: pageLeaving, initial: true) { _, now in keys.leaving = now }
        .background { CardAnchor { keys.anchor = $0 } }
    }
}

/// Esc, Return and keypad Enter while a card is up cancel the card and are
/// kept from the window, where Esc would close the panel. The card has no
/// default button, so all three keys reach the card first and go one way.
/// A local monitor sees the key before whatever holds the keys (nothing,
/// a button, a field editing), so every case goes one way. On a page sliding
/// out Esc stays the panel's. Only keys meant for the card's own window
/// count: a copy laid out to be measured, or one whose window is gone, takes
/// none.
@MainActor
private final class CardKeys {
    /// Esc, Return, keypad Enter.
    static let cancelKeys: Set<UInt16> = [53, 36, 76]

    var cancel: () -> Void = {}
    var leaving = false
    /// A view in the card layer: its window is the card's.
    weak var anchor: NSView?
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Self.cancelKeys.contains(event.keyCode) else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, !self.leaving, let window = self.anchor?.window, event.window === window else { return false }
                self.cancel()
                return true
            }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// An empty AppKit view handed to `report`, whose window is then read when
/// it is needed rather than kept.
private struct CardAnchor: NSViewRepresentable {
    let report: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        report(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { report(view) }
}

/// The surface of a card floated over a screen: the dragged Account row and
/// the "Remove Account" confirmation. The panel's own material (glass on 26, its
/// stand-in below) over a little of the window colour, an edge, and a shadow
/// drawn only outside it.
struct FloatingCardSurface: ViewModifier {
    /// The window colour laid under the text, on the glass: enough that the
    /// rows passing under the card do not read through into its lines, little
    /// enough that the card still looks like the panel and not a dark slab.
    static let frost: Double = 0.4

    let cornerRadius: CGFloat
    @SwiftUI.Environment(\.panelBackground) private var background

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(Color(nsColor: .windowBackgroundColor).opacity(Self.frost), in: shape)
            .modifier(PanelBackgroundModifier(background: background, cornerRadius: cornerRadius))
            .overlay(shape.strokeBorder(.primary.opacity(0.18)))
            .background { OutsideShadow(shape: shape) }
    }
}

/// A shadow drawn only outside its shape. Under a see-through card a plain
/// shadow shows through and greys the card.
private struct OutsideShadow<S: Shape>: View {
    let shape: S

    var body: some View {
        shape.fill(.black)
            .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
            .mask {
                Rectangle().padding(-24)
                    .overlay(shape.blendMode(.destinationOut))
                    .compositingGroup()
            }
    }
}

/// A round icon button: "‹" in a screen's header, the X on a login screen.
/// Drawn by hand rather than as an AppKit button, which ImageRenderer leaves
/// blank (render-states).
struct RoundIconButton: View {
    static let side: CGFloat = 24

    let systemName: String
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: Self.side, height: Self.side)
                .background(Circle().fill(PanelFill(0.10)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .help(name)
    }
}

extension SubscreenView {
    /// The view to host and its height: as tall as the content up to
    /// `maxHeight`, past which the content scrolls under the header.
    @MainActor
    static func fitted(_ view: SubscreenView, maxHeight: CGFloat) -> (view: SubscreenView, height: CGFloat) {
        fitted(view, as: fit(view, maxHeight: maxHeight))
    }

    /// `view` as `fit` lays it out: the fit `fit(_:maxHeight:)` gave a view
    /// made from the same values (`PanelFits`).
    static func fitted(_ view: SubscreenView, as fit: PanelPageFit) -> (view: SubscreenView, height: CGFloat) {
        var fitted = view
        fitted.contentMaxHeight = fit.limit
        return (fitted, fit.height)
    }

    /// The screen measured: its content's scroll height once it runs past
    /// `maxHeight`, and its own height.
    @MainActor
    static func fit(_ view: SubscreenView, maxHeight: CGFloat) -> PanelPageFit {
        var unlimited = view
        unlimited.contentMaxHeight = nil
        let full = PanelMeasure.height(of: unlimited)
        guard full > maxHeight else { return (nil, full) }
        var empty = view
        empty.contentMaxHeight = 0
        return (max(0, maxHeight - PanelMeasure.height(of: empty)), maxHeight)
    }
}
