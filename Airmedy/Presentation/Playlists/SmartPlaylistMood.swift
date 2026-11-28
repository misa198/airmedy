import SwiftUI

struct SmartPlaylistMood: View {
    @Environment(\.themePalette) private var palette
    let grid: MoodDensityGrid
    @Binding var selection: MoodPlaylistSelection

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("playlists.smart.mood_energy_axis")
                MoodDensityHeatmap(grid: grid, selection: $selection)
                    .frame(width: 320, height: 320)
                Text("playlists.smart.mood_danceability_axis")
                    .frame(maxWidth: .infinity)
                HStack(spacing: 5) {
                    Text("playlists.smart.mood_legend_few")
                    LinearGradient(colors: [palette.accent.opacity(0.2), palette.accent],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 120, height: 6)
                        .clipShape(.capsule)
                        .accessibilityHidden(true)
                    Text("playlists.smart.mood_legend_many")
                }
                .padding(.top, 5)
                Text("playlists.smart.mood_coverage_caption \(grid.analyzedCount) \(grid.totalCount)")
                    .accessibilityIdentifier("playlists.smart.moodCoverage")
            }
            .font(.caption)
            .foregroundStyle(palette.muted)
            .frame(width: 320)

            VStack(alignment: .leading, spacing: 8) {
                range("playlists.smart.mood_energy_axis", bounds: $selection.energy)
                range("playlists.smart.mood_danceability_axis", bounds: $selection.danceability)
                range("playlists.smart.mood_brightness", bounds: $selection.brightness)
            }
            .font(.callout)
        }
        if !selection.isValid {
            Text("playlists.smart.mood_invalid_box").font(.callout).foregroundStyle(palette.warning)
        }
    }

    private func range(_ label: LocalizedStringKey, bounds: Binding<MoodPlaylistSelection.Bounds>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).fontWeight(.semibold)
                Spacer()
                Text(bounds.wrappedValue.lower, format: .number.precision(.fractionLength(2)))
                Text(verbatim: "–")
                Text(bounds.wrappedValue.upper, format: .number.precision(.fractionLength(2)))
            }
            .monospacedDigit()
            .accessibilityHidden(true)

            boundSlider("playlists.smart.range_min", value: bounds.lower)
            boundSlider("playlists.smart.range_max", value: bounds.upper)
        }
        .padding(8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(label))
    }

    private func boundSlider(_ label: LocalizedStringResource, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(palette.muted)
                .accessibilityHidden(true)
            AppSlider(value: value, step: 0.01, label: label)
                .frame(maxWidth: .infinity)
        }
    }
}

private struct MoodDensityHeatmap: View {
    private enum DragMode {
        case draw(anchor: CGPoint)
        case move(CGRect)
    }

    @Environment(\.themePalette) private var palette
    @State private var dragMode: DragMode?
    let grid: MoodDensityGrid
    @Binding var selection: MoodPlaylistSelection

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawGrid(context, size: size)
                }
                quadrantLabels
                if let rect = selectionRect(size) {
                    let handles = corners(rect)
                    Rectangle()
                        .fill(palette.accent.opacity(0.18))
                        .overlay { Rectangle().strokeBorder(palette.text, lineWidth: 1.5) }
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    ForEach(handles.indices, id: \.self) { index in
                        Circle()
                            .fill(palette.surface)
                            .overlay { Circle().strokeBorder(palette.text, lineWidth: 1) }
                            .frame(width: 8, height: 8)
                            .position(handles[index])
                    }
                }
            }
            .background(palette.text.opacity(0.04))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { updateDrag($0, size: size) }
                .onEnded { value in
                    updateDrag(value, size: size)
                    dragMode = nil
                })
        }
        .accessibilityHidden(true)
    }

    private var quadrantLabels: some View {
        VStack {
            HStack {
                Text("playlists.smart.mood_quadrant_intense")
                Spacer()
                Text("playlists.smart.mood_quadrant_party")
            }
            Spacer()
            HStack {
                Text("playlists.smart.mood_quadrant_chill")
                Spacer()
                Text("playlists.smart.mood_quadrant_groove")
            }
        }
        .font(.caption)
        .foregroundStyle(palette.text)
        .padding(8)
    }

    private func drawGrid(_ context: GraphicsContext, size: CGSize) {
        let cellWidth = size.width / CGFloat(MoodDensityGrid.size)
        let cellHeight = size.height / CGFloat(MoodDensityGrid.size)
        let peak = grid.counts.compactMap { $0.max() }.max() ?? 0
        if peak > 0 {
            for x in grid.counts.indices {
                for y in grid.counts[x].indices where grid.counts[x][y] > 0 {
                    let rect = CGRect(x: CGFloat(x) * cellWidth,
                                      y: size.height - CGFloat(y + 1) * cellHeight,
                                      width: cellWidth, height: cellHeight)
                    let density = Double(grid.counts[x][y]) / Double(peak)
                    context.fill(Path(rect), with: .color(palette.accent.opacity(0.2 + density * 0.8)))
                }
            }
        }
        var axes = Path()
        axes.move(to: CGPoint(x: size.width / 2, y: 0))
        axes.addLine(to: CGPoint(x: size.width / 2, y: size.height))
        axes.move(to: CGPoint(x: 0, y: size.height / 2))
        axes.addLine(to: CGPoint(x: size.width, y: size.height / 2))
        context.stroke(axes, with: .color(palette.muted), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
    }

    private func selectionRect(_ size: CGSize) -> CGRect? {
        let x = selection.danceability
        let y = selection.energy
        guard x.isValid, y.isValid else { return nil }
        return CGRect(x: x.lower * size.width, y: (1 - y.upper) * size.height,
                      width: (x.upper - x.lower) * size.width, height: (y.upper - y.lower) * size.height)
    }

    /// Opposite corners have indices that add to three.
    private func corners(_ rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    private func updateDrag(_ drag: DragGesture.Value, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if dragMode == nil {
            let start = drag.startLocation
            if let rect = selectionRect(size) {
                let handles = corners(rect)
                if let corner = handles.firstIndex(where: { hypot($0.x - start.x, $0.y - start.y) <= 10 }) {
                    dragMode = .draw(anchor: handles[3 - corner])
                } else if rect.contains(start) {
                    dragMode = .move(rect)
                }
            }
            if dragMode == nil { dragMode = .draw(anchor: start) }
        }

        func clamp(_ value: CGFloat, to maximum: CGFloat) -> CGFloat { min(maximum, max(0, value)) }
        let rect: CGRect
        switch dragMode {
        case .draw(let anchor):
            let origin = CGPoint(x: clamp(anchor.x, to: size.width), y: clamp(anchor.y, to: size.height))
            let end = CGPoint(x: clamp(drag.location.x, to: size.width), y: clamp(drag.location.y, to: size.height))
            rect = CGRect(x: min(origin.x, end.x), y: min(origin.y, end.y),
                          width: abs(end.x - origin.x), height: abs(end.y - origin.y))
        case .move(let original):
            rect = CGRect(x: clamp(original.minX + drag.translation.width, to: size.width - original.width),
                          y: clamp(original.minY + drag.translation.height, to: size.height - original.height),
                          width: original.width, height: original.height)
        case nil:
            return
        }
        selection.danceability = .init(lower: rect.minX / size.width, upper: min(1, rect.maxX / size.width))
        selection.energy = .init(lower: max(0, 1 - rect.maxY / size.height), upper: 1 - rect.minY / size.height)
    }
}
