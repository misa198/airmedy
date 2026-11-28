import SwiftUI

struct RomanizedLyricsLayout: Layout {
    let trailing: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let arrangement = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? arrangement.width, height: arrangement.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(subviews, width: bounds.width)
        var y = bounds.minY
        for row in arrangement.rows {
            var x = bounds.minX + (trailing ? max(0, bounds.width - row.width) : 0)
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                           proposal: .init(width: item.size.width, height: nil))
                x += item.size.width
            }
            y += row.height + 3
        }
    }

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (rows: [Row], width: CGFloat, height: CGFloat) {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let subview = subviews[index]
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width <= width ? ideal : subview.sizeThatFits(.init(width: width, height: nil))
            if !row.items.isEmpty, row.width + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.items.append((index, size))
            row.width += size.width
            row.height = max(row.height, size.height)
        }
        if !row.items.isEmpty { rows.append(row) }
        return (rows, rows.map(\.width).max() ?? 0, rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * 3)
    }
}

struct KaraokeLyricsText: View, Animatable {
    let words: [LyricWord]
    let milliseconds: Double
    let dimmedOpacity: Double
    let dimmedColor: Color?
    let foreground: Color
    var dimming: Double = 1
    var rowOpacity: Double? = nil
    var glowEnabled = false

    static func wordGlow(startTime: Int, endTime: Int, at milliseconds: Double) -> Double {
        guard endTime > startTime else { return 0 }
        func smooth(_ value: Double) -> Double {
            let t = min(1, max(0, value))
            return t * t * (3 - 2 * t)
        }
        return smooth((milliseconds - Double(startTime)) / min(180, Double(endTime) - Double(startTime)))
            * (1 - smooth((milliseconds - Double(endTime)) / 500))
    }

    var animatableData: Double {
        get { dimming }
        set { dimming = newValue }
    }

    var body: some View {
        // Keep unsung text steady while the whole row fades into its active emphasis.
        let baseOpacity = rowOpacity.map { min(1, dimmedOpacity / max($0, 0.001)) } ?? dimmedOpacity
        let brightening = 1 - dimming
        let unsungColor = brightening == 0 ? dimmedColor : dimmedColor?.mix(with: foreground, by: brightening)
        return words.enumerated().reduce(Text(verbatim: "")) { text, item in
            let word = item.element
            let segment = Text(verbatim: word.word).customAttribute(
                TimedWord(index: item.offset, startTime: word.startTime, endTime: word.endTime)
            )
            return Text("\(text)\(segment)")
        }
        .textRenderer(KaraokeRenderer(milliseconds: milliseconds,
                                      dimmedOpacity: baseOpacity + (1 - baseOpacity) * brightening,
                                      dimmedColor: unsungColor, glowEnabled: glowEnabled))
    }
}

private struct TimedWord: TextAttribute {
    let index: Int
    let startTime: Int
    let endTime: Int
}

private struct KaraokeRenderer: TextRenderer {
    let milliseconds: Double
    let dimmedOpacity: Double
    let dimmedColor: Color?
    let glowEnabled: Bool

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // One word may occupy several runs when it wraps or uses fallback fonts.
        var wordWidths: [Int: CGFloat] = [:]
        for line in layout {
            for run in line {
                if let word = run[TimedWord.self] {
                    wordWidths[word.index, default: 0] += run.typographicBounds.width
                }
            }
        }

        var offsets: [Int: CGFloat] = [:]
        for line in layout {
            for run in line {
                guard let word = run[TimedWord.self] else {
                    context.draw(run)
                    continue
                }
                let progress = LyricsTimeline.wordProgress(startTime: word.startTime, endTime: word.endTime, at: milliseconds)
                let bounds = run.typographicBounds.rect
                let offset = offsets[word.index, default: 0]
                offsets[word.index] = offset + bounds.width
                let sungWidth = wordWidths[word.index, default: 0] * progress - offset
                if glowEnabled, sungWidth > 0 {
                    let glow = KaraokeLyricsText.wordGlow(startTime: word.startTime, endTime: word.endTime, at: milliseconds)
                    if glow > 0 {
                        var halo = context
                        halo.opacity *= glow * 0.42
                        halo.addFilter(.blur(radius: bounds.height * 0.12))
                        halo.drawLayer { glyphs in
                            // Clip the glyphs before blurring so unsung fragments never emit glow.
                            if sungWidth < bounds.width {
                                glyphs.clip(to: Path(CGRect(x: bounds.minX - bounds.height, y: bounds.minY - bounds.height,
                                                           width: bounds.height + sungWidth, height: bounds.height * 3)))
                            }
                            glyphs.draw(run)
                        }
                    }
                }
                draw(run, sungWidth: sungWidth, bounds: bounds, in: context)
            }
        }
    }

    private func draw(_ run: Text.Layout.Run, sungWidth: CGFloat, bounds: CGRect, in context: GraphicsContext) {
        if sungWidth >= bounds.width {
            context.draw(run)
            return
        }
        let padded = bounds.insetBy(dx: -bounds.height, dy: -bounds.height)
        var unsung = context
        if sungWidth > 0 {
            let mask = Path(CGRect(x: padded.minX, y: padded.minY, width: bounds.minX + sungWidth - padded.minX,
                                   height: padded.height))
            unsung.clip(to: mask, options: .inverse)
            var sung = context
            sung.clip(to: mask)
            sung.draw(run)
        }

        if let dimmedColor {
            unsung.drawLayer { glyphs in
                glyphs.draw(run)
                glyphs.blendMode = .sourceIn
                glyphs.fill(Path(padded), with: .color(dimmedColor))
            }
        } else {
            unsung.opacity *= dimmedOpacity
            unsung.draw(run)
        }
    }
}
