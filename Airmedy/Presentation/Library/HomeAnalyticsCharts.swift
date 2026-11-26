import Charts
import SwiftUI

struct HomeAnalyticsTimeline: View {
    enum Kind { case growth, listening }

    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedDate: Date?

    let points: [AnalyticsPoint]
    let kind: Kind
    let range: ListeningRange
    var emptyMessage: LocalizedStringKey? = nil

    private var unit: Calendar.Component {
        guard range == .all else { return .day }
        return kind == .growth ? .year : .month
    }

    private var dateFormat: Date.FormatStyle {
        let format = Date.FormatStyle(locale: locale)
        switch unit {
        case .year: return format.year()
        case .month: return format.month(.abbreviated).year(.twoDigits)
        default: return format.month(.abbreviated).day()
        }
    }

    private var selected: AnalyticsPoint? {
        guard let selectedDate else { return nil }
        return points.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    var body: some View {
        ZStack {
            if let emptyMessage {
                Text(emptyMessage)
                    .font(.callout)
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            } else {
                chart
                    .transition(.scale(scale: 0.9, anchor: .bottom))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 172)
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: emptyMessage == nil)
        .onChange(of: range) { selectedDate = nil }
        .onChange(of: points) { selectedDate = nil }
    }

    private var chart: some View {
        let selected = self.selected
        let reduceMotion = self.reduceMotion
        let dateLabel = String(localized: "analytics.date", locale: locale)
        let valueLabel = kind == .growth
            ? String(localized: "analytics.library_tracks", locale: locale)
            : String(localized: "analytics.total_time", locale: locale)
        return VStack(alignment: .trailing, spacing: 4) {
            HStack {
                Spacer(minLength: 0)
                if let selected {
                    Text(selected.date.formatted(dateFormat))
                    Text(label(for: selected.value))
                        .fontWeight(.semibold)
                }
            }
            .font(.caption)
            .foregroundStyle(palette.muted)
            .frame(height: 16)
            .accessibilityHidden(true)
            Chart {
                ForEach(points) { point in
                    let date = PlottableValue.value(Text(verbatim: dateLabel), point.date, unit: unit)
                    let value = PlottableValue.value(Text(verbatim: valueLabel), point.value)
                    if kind == .growth {
                        AreaMark(x: date, y: value)
                            .interpolationMethod(.monotone)
                            .foregroundStyle(.linearGradient(
                                colors: [palette.accent.opacity(0.42), palette.accent.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom))
                            .accessibilityHidden(true)
                        LineMark(x: date, y: value)
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(palette.accent)
                            .accessibilityLabel(Text(point.date.formatted(dateFormat)))
                            .accessibilityValue(Text(label(for: point.value)))
                        if points.count == 1 {
                            PointMark(x: date, y: value)
                                .foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
                        }
                    } else {
                        BarMark(x: date, y: value, width: .ratio(0.62))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                            .foregroundStyle(.linearGradient(
                                colors: [palette.accent, palette.accent.opacity(0.38)],
                                startPoint: .top, endPoint: .bottom))
                            .accessibilityLabel(Text(point.date.formatted(dateFormat)))
                            .accessibilityValue(Text(label(for: point.value)))
                    }
                }
                if let selected {
                    RuleMark(x: .value(Text(verbatim: dateLabel), selected.date, unit: unit))
                        .foregroundStyle(palette.muted.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .accessibilityHidden(true)
                }
            }
            .chartPlotStyle { plot in
                // Animate the rendered plot so Charts can lay out each range at its final scale.
                plot.keyframeAnimator(initialValue: 1.0, trigger: range) { plot, progress in
                    plot.scaleEffect(x: reduceMotion ? 1 : 0.88 + 0.12 * progress,
                                     y: reduceMotion ? 1 : 0.72 + 0.28 * progress,
                                     anchor: .bottomTrailing)
                } keyframes: { _ in
                    MoveKeyframe(0)
                    CubicKeyframe(1, duration: 0.42)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { axis in
                    AxisTick().foregroundStyle(palette.separator)
                    if let date = axis.as(Date.self) {
                        AxisValueLabel { Text(date.formatted(dateFormat)).foregroundStyle(palette.muted) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { axis in
                    AxisGridLine().foregroundStyle(palette.separator)
                    if let number = axis.as(Double.self), number >= 0, number < Double(Int.max) {
                        AxisValueLabel { Text(label(for: Int(number))).foregroundStyle(palette.muted) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point): select(point, proxy: proxy, geometry: geometry)
                            case .ended: selectedDate = nil
                            }
                        }
                        .onTapGesture { point in
                            select(point, proxy: proxy, geometry: geometry)
                        }
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 152)
            .accessibilityLabel(Text(kind == .growth ? "analytics.library_growth" : "analytics.activity"))
        }
    }

    private func select(_ point: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let anchor = proxy.plotFrame, geometry[anchor].contains(point) else {
            selectedDate = nil
            return
        }
        selectedDate = proxy.value(atX: point.x - geometry[anchor].minX, as: Date.self)
    }

    private func label(for value: Int) -> String {
        kind == .growth ? value.formatted(.number.locale(locale)) : analyticsDuration(value, locale: locale)
    }
}

struct HomeAnalyticsSlice: Identifiable {
    let id: String
    let title: String
    let value: Int
    let color: Color

    static let colors: [Color] = [.blue, .purple, .teal, .orange, .pink, .gray]
}

struct HomeAnalyticsDonut: View {
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    let slices: [HomeAnalyticsSlice]
    let duration: Bool

    var body: some View {
        let total = slices.reduce(0) { $0 + $1.value }
        let sectors = slices.filter { $0.value > 0 }
        VStack(spacing: 12) {
            Chart(sectors) { slice in
                SectorMark(angle: .value(Text("analytics.share"), slice.value), innerRadius: .ratio(0.64),
                           angularInset: sectors.count == 1 ? 0 : 1.5)
                    .cornerRadius(3)
                    .foregroundStyle(slice.color)
                    .accessibilityLabel(Text(verbatim: slice.title))
                    .accessibilityValue(Text(summary(slice, total: total)))
            }
            .chartLegend(.hidden)
            .frame(width: 136, height: 136)

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(slices) { slice in
                    GridRow {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Circle().fill(slice.color).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(verbatim: slice.title).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text(formattedValue(slice.value)).gridColumnAlignment(.trailing)
                        Text(percentage(slice.value, total: total)).gridColumnAlignment(.trailing)
                    }
                }
            }
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity)
    }

    private func formattedValue(_ value: Int) -> String {
        duration ? analyticsDuration(value, locale: locale) : value.formatted(.number.locale(locale))
    }

    private func percentage(_ value: Int, total: Int) -> String {
        (Double(value) / Double(total)).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    private func summary(_ slice: HomeAnalyticsSlice, total: Int) -> String {
        "\(formattedValue(slice.value)), \(percentage(slice.value, total: total))"
    }
}

func analyticsDuration(_ seconds: Int, locale: Locale) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated,
                                                maximumUnitCount: 2).locale(locale))
}
