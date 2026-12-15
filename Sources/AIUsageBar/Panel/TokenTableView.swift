import SwiftUI
import UsageCore

/// The token part of the Usage Panel, under the Account blocks: the table and
/// the chart, or "Reading token logs…" in their place during the first read.
struct TokenSectionView: View {
    let model: PanelModel
    var onPickChartUnit: (ChartUnit) -> Void = { _ in }
    /// A bar drawn as if the pointer were on it (render-states shows the hover text).
    var chartHover: String?

    var body: some View {
        if model.tokenReadingText != nil || model.tokenTable != nil || model.usageChart != nil {
            Divider().opacity(0.5)
            if let reading = model.tokenReadingText {
                Text(reading).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            if let table = model.tokenTable {
                TokenTableView(table: table)
            }
            if let chart = model.usageChart {
                UsageChartView(chart: chart, onPick: onPickChartUnit, initialHover: chartHover)
            }
            if let line = model.macTotalsLine {
                if line.isWarning {
                    WarningText(text: line.text)
                } else {
                    Text(line.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// "Tokens · API-equivalent cost": tokens over cost for today, 7 and 30 days.
struct TokenTableView: View {
    let table: PanelTokenTable

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(PanelTokenTable.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(PanelTokenTable.columns, id: \.self) { Text($0) }
                }
                .foregroundStyle(.secondary)
                .font(.system(size: 10.5))
                ForEach(table.rows) { row in
                    rowView(row, bold: false)
                }
                if let total = table.total {
                    Divider().gridCellUnsizedAxes(.horizontal).opacity(0.5)
                    rowView(total, bold: true)
                }
            }
            .font(.system(size: 11.5))
            .monospacedDigit()
            if let footnote = table.footnote {
                Text(footnote).font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
    }

    private func rowView(_ row: PanelTokenRow, bold: Bool) -> some View {
        GridRow {
            // The name column takes whatever width the numbers leave, so the
            // table spans the panel and the last column ends where the Account
            // blocks do.
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name).fontWeight(bold ? .semibold : .regular)
                    .lineLimit(1).truncationMode(.middle)
                if let mac = row.otherMac {
                    Text(mac).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .gridColumnAlignment(.leading)
            ForEach(Array(zip(PanelTokenTable.columns, row.cells)), id: \.0) { column, cell in
                VStack(alignment: .trailing, spacing: 0) {
                    Text(cell.tokens).fontWeight(bold ? .semibold : .regular)
                    Text(cell.cost).font(.system(size: 10.5)).fontWeight(bold ? .semibold : .regular)
                        .foregroundStyle(bold ? .primary : .secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel([row.name, row.otherMac, column, cell.tokens, cell.cost].compactMap { $0 }.joined(separator: ", "))
            }
        }
    }
}
