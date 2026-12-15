import AppKit
import SwiftUI
import UsageCore

/// The "Reset credits" line under an Account's Window rows: the name from the
/// left column's x, in the Window names' font and colour, and at the right
/// end the chip. With one or more left the chip is a small capsule button,
/// "N available", that opens the popover of rows (`ResetCreditsController`);
/// with none it is a dimmed "None" that cannot be pressed. The name is not a
/// Window name: it may run under where a bar would be and never widens the
/// left column.
struct ResetCreditLineView: View {
    let line: PanelResetCredits
    var isOpen = false
    var onToggle: () -> Void = {}
    var onAnchor: ((NSView) -> Void)?

    var body: some View {
        HStack(spacing: AccountHeadGrid.gap) {
            Text(PanelResetCredits.screenTitle)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            // The chip's text ends where the Window rows' reset text does; the
            // capsule's padding reaches out into the panel's margin.
            ResetCreditChipView(line: line, isOpen: isOpen, onToggle: onToggle, onAnchor: onAnchor)
                .padding(.trailing, -ResetCreditChipView.trailingOutset(line))
        }
    }
}

/// The chip at the right end of the "Reset credits" line. Every string comes from
/// `PanelResetCredits`. The app shows credits and never spends one, so the
/// model's claim fields (buttons, results, "Check Again") are not drawn.
struct ResetCreditChipView: View {
    nonisolated static let height: CGFloat = 20
    nonisolated static let padding: CGFloat = 8

    /// How far the chip reaches past the end of its text: the capsule's
    /// padding, or nothing for the bare "None".
    nonisolated static func trailingOutset(_ line: PanelResetCredits) -> CGFloat {
        line.isChipEnabled ? padding : 0
    }

    /// The capsule's width for `text`, as drawn.
    static func width(_ text: String) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2 * padding
    }

    let line: PanelResetCredits
    /// Its popover is up; the chip is drawn pressed.
    var isOpen = false
    var onToggle: () -> Void = {}
    /// Hands over the chip's AppKit view once it is in a window, for the
    /// popover to point at. Nil where nothing opens one (render-states).
    var onAnchor: ((NSView) -> Void)?
    @SwiftUI.Environment(\.colorScheme) private var scheme

    /// The text's step colour; nil keeps the default text colour.
    private var stepColor: Color? {
        line.chipLevel.map { Color(rgb: Palette.text($0, scheme.appearance)) }
    }

    /// A coloured chip keeps its light capsule open too, so its text still
    /// reads at 4.5:1; the border tells it is open.
    private var fill: Double {
        stepColor == nil ? (isOpen ? 0.20 : 0.10) : Palette.stagedChipFill
    }

    var body: some View {
        if line.isChipEnabled {
            Button(action: onToggle) { chip.contentShape(ChipCapsule()) }
                .buttonStyle(.plain)
                .accessibilityLabel(line.accessibilityLabel)
        } else {
            Text(line.chipText)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(.secondary)
                .opacity(0.6)
                .frame(height: Self.height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(line.accessibilityLabel)
        }
    }

    private var chip: some View {
        Text(line.chipText)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(stepColor ?? .primary)
            .padding(.horizontal, Self.padding)
            .frame(height: Self.height)
            .background(.primary.opacity(fill), in: ChipCapsule())
            .overlay {
                if isOpen, let stepColor {
                    // Inset by half the line so the whole border sits inside the capsule.
                    let width = Palette.stagedChipOpenBorder
                    ChipCapsule().stroke(stepColor, lineWidth: width).padding(width / 2)
                }
            }
            .background {
                if let onAnchor { ChipAnchor(report: onAnchor) }
            }
    }
}

/// The chip's capsule, the path a click on the open chip is judged on
/// (`PanelClickMap.chipTakes`).
private struct ChipCapsule: Shape {
    func path(in rect: CGRect) -> Path {
        Path(PanelClickMap.chipPath(in: rect))
    }
}

/// A plain AppKit view behind the chip. It reports itself only once it is in
/// a window, and never from a copy `PanelMeasure` lays out on its own window
/// (`panelMeasuring`): that copy must not take the place of the one on screen.
private struct ChipAnchor: NSViewRepresentable {
    let report: (NSView) -> Void

    final class AnchorView: NSView {
        var report: ((NSView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { report?(self) }
        }
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.report = context.environment.panelMeasuring ? nil : report
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.report = context.environment.panelMeasuring ? nil : report
        if view.window != nil { view.report?(view) }
    }
}

/// What the popover over a chip holds: one row per credit, numbered in
/// circles joined by a line, the kind in bold over its expiry, the time left
/// on the right. Before the list is read it is already as tall as the rows
/// the chip counts (`ResetCreditPopoverMotion.rowSlots`), with "Loading…"
/// or "Couldn't load the list" in the middle of that room, so the list coming in
/// does not resize it. Rows read again are dimmed rather than pushed down.
struct ResetCreditPopoverView: View {
    nonisolated static let width: CGFloat = 272

    let line: PanelResetCredits

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let slots = ResetCreditPopoverMotion.rowSlots(for: line)
            if line.rows.isEmpty {
                let status = Text(line.statusText ?? "").foregroundStyle(.secondary)
                if slots > 0 {
                    // Rows nobody sees hold the height the list will take.
                    VStack(spacing: 0) {
                        ForEach(0..<slots, id: \.self) { index in
                            ResetCreditRowView(number: index + 1, kind: " ", expiry: " ", timeLeft: "", isLast: index == slots - 1)
                        }
                    }
                    .opacity(0)
                    .accessibilityHidden(true)
                    .overlay(alignment: .leading) { status }
                } else {
                    status.padding(.vertical, 2)
                }
            } else {
                ForEach(Array(line.rows.enumerated()), id: \.element.id) { index, row in
                    ResetCreditRowView(row: row, isLast: index == line.rows.count - 1)
                }
                .opacity(line.statusText == nil ? 1 : 0.5)
            }
        }
        .font(.system(size: 12))
        .padding(14)
        .frame(width: Self.width, alignment: .leading)
        // Named as its chip, so VoiceOver says whose rows these are.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(line.accessibilityLabel)
    }
}

private struct ResetCreditRowView: View {
    let number: Int
    let kind: String
    let expiry: String
    let timeLeft: String
    let isLast: Bool
    /// The circle's fill step; nil for a row that only holds room, drawn grey.
    var level: UsageLevel?
    var accessibilityName = ""
    @SwiftUI.Environment(\.colorScheme) private var scheme

    init(number: Int, kind: String, expiry: String, timeLeft: String, isLast: Bool) {
        self.number = number
        self.kind = kind
        self.expiry = expiry
        self.timeLeft = timeLeft
        self.isLast = isLast
    }

    init(row: PanelResetCreditRow, isLast: Bool) {
        self.init(number: row.number, kind: row.kindText, expiry: row.expiryText, timeLeft: row.timeLeftText, isLast: isLast)
        level = row.level
        accessibilityName = row.accessibilityLabel
    }

    private var circleFill: Color {
        guard let level else { return .primary.opacity(0.12) }
        return Color(rgb: Palette.text(level, scheme.appearance))
    }

    private var numberColor: Color {
        level == nil ? .primary : Color(rgb: Palette.circleNumber(scheme.appearance))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 3) {
                Text(String(number))
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(numberColor)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(circleFill))
                if !isLast {
                    Rectangle().fill(.primary.opacity(0.18))
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(kind).fontWeight(.semibold).lineLimit(1)
                Text(expiry).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.top, 1)
            .padding(.bottom, isLast ? 0 : 12)
            Spacer(minLength: 8)
            Text(timeLeft)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .padding(.top, 2)
        }
        // The joining line stretches only as tall as the row's text.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityName)
    }
}

/// render-states only: an NSPopover is its own window and does not draw
/// offscreen, so the pictures draw its content on a bubble whose tail points
/// down at the chip's middle.
struct ResetCreditPopoverStandIn: View {
    let line: PanelResetCredits
    /// From the bubble's trailing edge to the tail's tip.
    let tailInset: CGFloat
    @SwiftUI.Environment(\.colorScheme) private var scheme

    nonisolated static let tail: CGFloat = 8

    var body: some View {
        let fill = scheme == .dark ? Color(white: 0.17) : Color(white: 0.99)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ResetCreditPopoverView(line: line)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
            .overlay(alignment: .bottomTrailing) {
                Tail().fill(fill)
                    .frame(width: Self.tail * 2, height: Self.tail)
                    .offset(x: -(tailInset - Self.tail), y: Self.tail)
            }
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }

    private struct Tail: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.closeSubpath()
            return path
        }
    }
}
