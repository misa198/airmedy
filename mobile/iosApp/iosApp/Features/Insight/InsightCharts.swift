import Charts
import SwiftUI

struct InsightTimeline: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.locale) private var locale
    @State private var selectedDate: Date?

    let points: [InsightPoint]
    let interval: Calendar.Component
    var isListening = false

    private var dateFormat: Date.FormatStyle {
        let format = Date.FormatStyle(locale: locale)
        switch interval {
        case .year: return format.year()
        case .month: return format.month(.abbreviated).year(.twoDigits)
        default: return format.month(.abbreviated).day()
        }
    }

    private var selected: InsightPoint? {
        guard let selectedDate else { return nil }
        return points.min {
            abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate))
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let selected = selected
            HStack {
                if let selected {
                    Text(selected.date.formatted(dateFormat))
                    Text(label(selected.value)).fontWeight(.semibold)
                }
            }
            .font(.caption)
            .foregroundStyle(colors.textMuted)
            .frame(minHeight: 16)
            .accessibilityHidden(true)

            Chart {
                ForEach(points) { point in
                    let date = PlottableValue.value(Text("insight_date"), point.date, unit: interval)
                    let value = PlottableValue.value(
                        Text(isListening ? "insight_total_time" : "insight_total_tracks"), point.value)
                    if isListening {
                        BarMark(x: date, y: value, width: .ratio(0.62))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                            .foregroundStyle(.linearGradient(
                                colors: [colors.primary, colors.primary.opacity(0.4)], startPoint: .top, endPoint: .bottom))
                            .accessibilityLabel(Text(point.date.formatted(dateFormat)))
                            .accessibilityValue(Text(label(point.value)))
                    } else {
                        AreaMark(x: date, y: value)
                            .interpolationMethod(.monotone)
                            .foregroundStyle(.linearGradient(
                                colors: [colors.primary.opacity(0.42), colors.primary.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom))
                            .accessibilityHidden(true)
                        LineMark(x: date, y: value)
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            .foregroundStyle(colors.primary)
                            .accessibilityLabel(Text(point.date.formatted(dateFormat)))
                            .accessibilityValue(Text(label(point.value)))
                        if points.count == 1 {
                            PointMark(x: date, y: value)
                                .foregroundStyle(colors.primary)
                                .accessibilityHidden(true)
                        }
                    }
                }
                if let selected {
                    RuleMark(x: .value(Text("insight_date"), selected.date, unit: interval))
                        .foregroundStyle(colors.textMuted.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .accessibilityHidden(true)
                }
            }
            .chartXSelection(value: $selectedDate)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { axis in
                    AxisTick().foregroundStyle(colors.borderGlass)
                    if let date = axis.as(Date.self) {
                        AxisValueLabel { Text(date.formatted(dateFormat)).foregroundStyle(colors.textMuted) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { axis in
                    AxisGridLine().foregroundStyle(colors.borderGlass)
                    if let value = axis.as(Double.self), value >= 0, let integer = Int(exactly: value) {
                        AxisValueLabel { Text(label(integer)).foregroundStyle(colors.textMuted) }
                    }
                }
            }
            .frame(height: 152)
            .accessibilityLabel(Text(isListening ? "insight_activity_description" : "insight_library_growth_description"))
        }
        .onChange(of: points) { selectedDate = nil }
        .onChange(of: interval) { selectedDate = nil }
    }

    private func label(_ value: Int) -> String {
        isListening ? insightDuration(value, locale: locale) : value.formatted(.number.locale(locale))
    }
}

struct InsightDonut: View {
    struct Slice: Identifiable {
        let id: Int
        let title: Text
        let value: Int
        let color: Color
    }

    @Environment(\.airmedyColors) private var colors
    @Environment(\.locale) private var locale

    let slices: [Slice]
    let summary: Text
    var isDuration = false

    var body: some View {
        let total = slices.reduce(0) { $0 + $1.value }
        let sectors = slices.filter { $0.value > 0 }
        VStack(spacing: 16) {
            Chart(sectors) { slice in
                SectorMark(angle: .value(Text("insight_share"), slice.value), innerRadius: .ratio(0.68),
                           angularInset: sectors.count == 1 ? 0 : 1.5)
                    .cornerRadius(3)
                    .foregroundStyle(slice.color)
                    .accessibilityLabel(slice.title)
                    .accessibilityValue(Text("\(label(slice.value)), \(percentage(slice.value, total: total))"))
            }
            .chartLegend(.hidden)
            .frame(width: 144, height: 144)
            .overlay {
                summary.font(.headline).multilineTextAlignment(.center)
                    .padding(.horizontal, 26)
                    .allowsHitTesting(false)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(slices) { slice in
                    GridRow {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(slice.color).frame(width: 8, height: 8).accessibilityHidden(true)
                            slice.title.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text(label(slice.value)).gridColumnAlignment(.trailing)
                        Text(percentage(slice.value, total: total)).gridColumnAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(colors.textMuted)
        }
        .frame(maxWidth: .infinity)
    }

    private func label(_ value: Int) -> String {
        isDuration ? insightDuration(value, locale: locale) : value.formatted(.number.locale(locale))
    }

    private func percentage(_ value: Int, total: Int) -> String {
        (total > 0 ? Double(value) / Double(total) : 0)
            .formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
}

func insightDuration(_ seconds: Int, locale: Locale) -> String {
    Duration.seconds(seconds).formatted(.units(
        allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(locale))
}
