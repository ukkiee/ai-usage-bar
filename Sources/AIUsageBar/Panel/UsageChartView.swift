import SwiftUI
import UsageCore

/// The Usage Chart: 30 bars in one colour, the unit switch in its header and
/// the highest day under it. Hovering a bar shows its date and value above it.
struct UsageChartView: View {
    static let height: CGFloat = 72
    static let barSpacing: CGFloat = 3
    /// Room the hover tip takes; it never rises past the top of the bars.
    static let tipHeight: CGFloat = 22

    let chart: PanelUsageChart
    let onPick: (ChartUnit) -> Void
    @State private var hovered: String?
    @SwiftUI.Environment(\.colorScheme) private var scheme

    init(chart: PanelUsageChart, onPick: @escaping (ChartUnit) -> Void, initialHover: String? = nil) {
        self.chart = chart
        self.onPick = onPick
        _hovered = State(initialValue: initialHover)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(chart.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                UnitSwitch(selected: chart.unit, onPick: onPick)
            }
            bars
            axis
            HStack {
                Spacer()
                Text(chart.peakText).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
    }

    private var bars: some View {
        HStack(alignment: .bottom, spacing: Self.barSpacing) {
            ForEach(Array(chart.bars.enumerated()), id: \.element.id) { index, bar in
                column(bar, index: index)
            }
        }
        .frame(height: Self.height)
        .overlay(alignment: .bottom) {
            // The baseline: all a chart of zeros shows.
            Rectangle().fill(.primary.opacity(0.15)).frame(height: 1)
        }
        .overlay { hoverArea }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(chart.title)
    }

    /// One hover area over the whole row picks the bar from x. Hover on each bar
    /// would end in the gaps between bars and drop the tip and the dimming there.
    private var hoverArea: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let point):
                        let index = Self.barIndex(atX: point.x, width: proxy.size.width, count: chart.bars.count, spacing: Self.barSpacing)
                        let id = index.map { chart.bars[$0].id }
                        if hovered != id { hovered = id }
                    case .ended:
                        hovered = nil
                    }
                }
        }
        .accessibilityHidden(true)
    }

    /// The bar under x in a row of equal bars, or the nearer one in a gap; nil outside the row.
    static func barIndex(atX x: CGFloat, width: CGFloat, count: Int, spacing: CGFloat) -> Int? {
        guard count > 0, x >= 0, x <= width else { return nil }
        let slot = (width + spacing) / CGFloat(count)
        guard slot > 0 else { return nil }
        return min(count - 1, max(0, Int(((x + spacing / 2) / slot).rounded(.down))))
    }

    private func column(_ bar: PanelChartBar, index: Int) -> some View {
        let height = Self.height * CGFloat(bar.share)
        return ZStack(alignment: .bottom) {
            Color.clear
            UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                .fill(Color(rgb: Palette.chart(scheme.appearance)).opacity(hovered == nil || hovered == bar.id ? 1 : 0.55))
                .frame(height: height)
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: tipAlignment(index)) {
            if hovered == bar.id {
                Text(bar.hoverText)
                    .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                    .fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                    .offset(y: -min(height + 4, Self.height - Self.tipHeight))
                    .allowsHitTesting(false)
            }
        }
        .zIndex(hovered == bar.id ? 1 : 0)
        .accessibilityElement()
        .accessibilityLabel(bar.hoverText)
    }

    /// Tips near either end grow inward so they stay inside the panel.
    private func tipAlignment(_ index: Int) -> Alignment {
        if index < 6 { return .bottomLeading }
        if index >= chart.bars.count - 6 { return .bottomTrailing }
        return .bottom
    }

    private var axis: some View {
        HStack(spacing: Self.barSpacing) {
            ForEach(Array(chart.bars.enumerated()), id: \.element.id) { index, bar in
                Color.clear
                    .frame(maxWidth: .infinity)
                    // A label near the right end ends at its bar instead of running off the panel.
                    .overlay(alignment: index >= chart.bars.count - 3 ? .trailing : .leading) {
                        if let label = bar.axisLabel {
                            Text(label).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize()
                        }
                    }
            }
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

/// "Cost | Tokens": two small buttons, the picked one filled.
private struct UnitSwitch: View {
    let selected: ChartUnit
    let onPick: (ChartUnit) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ChartUnit.allCases, id: \.self) { unit in
                Button { onPick(unit) } label: {
                    Text(unit.label)
                        .font(.system(size: 10.5, weight: unit == selected ? .semibold : .regular))
                        .foregroundStyle(unit == selected ? .primary : .secondary)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(unit == selected ? AnyShapeStyle(.primary.opacity(0.14)) : AnyShapeStyle(.clear), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(unit == selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: Capsule())
    }
}
