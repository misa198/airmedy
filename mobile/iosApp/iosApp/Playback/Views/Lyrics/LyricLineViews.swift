import SwiftUI

/// Type sizes for the fullscreen lyrics. macOS immersive lyrics use 40 / 24 pt; the phone keeps
/// the same proportions at a size that fits several lines on screen.
struct LyricsTypography: Equatable {
    var main: CGFloat = 30
    var background: CGFloat { main * 0.6 }
    var subline: CGFloat { main * 0.6 }
    var credit: CGFloat { main * 0.7 }

    static let standard = LyricsTypography()
}

/// Foreground colors on the dark player surface.
enum LyricsPalette {
    static let text = Color.white
    static let muted = Color(white: 0.55)
}

/// One lyric line in the fullscreen player (macOS `PlaybackLyricLine` with `immersive`).
struct PlaybackLyricLine: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let line: TimedLyrics.Line
    let selection: LyricsAuxiliarySelection
    let highlighted: Bool
    let hasWordTiming: Bool
    let isBrowsing: Bool
    let time: Double
    let inactiveOpacity: Double
    var rowOpacity: Double = 1
    var glowEnabled = false
    var typography = LyricsTypography.standard

    private var emphasisAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.32)
    }

    var body: some View {
        let alignment: HorizontalAlignment = line.isDuet ? .trailing : .leading
        let fontSize = line.isBG ? typography.background : typography.main
        let romanizationFont = Font.system(size: fontSize * 0.5, weight: .medium)
        let increasedContrast = contrast == .increased
        let opacity = highlighted || isBrowsing || !increasedContrast ? 1.0 : inactiveOpacity
        let romanization = line.romanization(for: selection)
        let aligned = romanization?.alignedWords ?? []
        let hasAlignedRomanization = aligned.count == line.words.count && aligned.contains { !$0.isEmpty }
        return VStack(alignment: alignment, spacing: 4) {
            Group {
                if hasAlignedRomanization, let romanization {
                    RomanizedLyricsLayout(trailing: line.isDuet) {
                        ForEach(line.words.indices, id: \.self) { index in
                            let original = line.words[index]
                            let word = TimedLyrics.Word(startTime: original.startTime, endTime: original.endTime,
                                                        text: original.text.trimmingCharacters(in: .whitespaces))
                            let pronunciation = TimedLyrics.Word(startTime: word.startTime, endTime: word.endTime,
                                                                 text: aligned[index].isEmpty ? "\u{00A0}" : aligned[index])
                            VStack(alignment: .leading, spacing: 2) {
                                lyricText([word])
                                lyricText([pronunciation])
                                    .font(romanizationFont)
                                    .opacity(0.8)
                            }
                            .padding(.trailing, original.text.last?.isWhitespace == true ? fontSize / 4 : 0)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "\(line.text), \(romanization.text)"))
                } else {
                    lyricText(line.words)
                }
                if let romanization, !hasAlignedRomanization {
                    Text(verbatim: romanization.text)
                        .font(romanizationFont)
                        .opacity(0.8)
                }
            }
            .font(.system(size: fontSize, weight: .bold))
            .lineSpacing(3)
            .transition(.identity)
            .modifier(LyricEmphasis(increasedContrast: increasedContrast, opacity: opacity))
            .animation(emphasisAnimation, value: isBrowsing)
            .animation(highlighted && hasWordTiming ? nil : emphasisAnimation, value: opacity)
            if let translation = line.translation(for: selection) {
                AuxiliaryLyricText(text: translation, opacity: opacity, increasedContrast: increasedContrast,
                                   animation: emphasisAnimation)
                    .font(.system(size: typography.subline, weight: .bold))
            }
        }
        .multilineTextAlignment(line.isDuet ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: line.isDuet ? .trailing : .leading)
    }

    @ViewBuilder
    private func lyricText(_ words: [TimedLyrics.Word]) -> some View {
        if hasWordTiming {
            let usesRowOpacity = contrast != .increased
            KaraokeLyricsText(words: words, milliseconds: time,
                              dimmedOpacity: inactiveOpacity,
                              dimmedColor: highlighted && contrast == .increased
                                ? LyricEmphasis.contrastColor(opacity: inactiveOpacity) : nil,
                              dimming: isBrowsing ? 0 : 1,
                              rowOpacity: usesRowOpacity ? rowOpacity : nil,
                              glowEnabled: glowEnabled && !isBrowsing && !reduceMotion && contrast != .increased)
        } else {
            Text(verbatim: words.map(\.text).joined())
        }
    }
}

struct AuxiliaryLyricText: View {
    let text: String
    let opacity: Double
    let increasedContrast: Bool
    let animation: Animation?

    var body: some View {
        Text(verbatim: text)
            .lineSpacing(2)
            .modifier(LyricEmphasis(increasedContrast: increasedContrast, opacity: increasedContrast ? opacity : 0.8))
            .animation(animation, value: opacity)
    }
}

struct LyricEmphasis: ViewModifier, Animatable {
    let increasedContrast: Bool
    var opacity: Double

    var animatableData: Double {
        get { opacity }
        set { opacity = newValue }
    }

    func body(content: Content) -> some View {
        content
            .foregroundStyle(increasedContrast ? Self.contrastColor(opacity: opacity) : LyricsPalette.text)
            .opacity(increasedContrast ? 1 : opacity)
    }

    static func contrastColor(opacity: Double) -> Color {
        LyricsPalette.muted.mix(with: LyricsPalette.text, by: (opacity - 0.4) / 0.6)
    }
}

/// Lays out romanized words with their pronunciation below each word, wrapping like text (macOS).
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

/// Word-timed text whose sung part brightens left to right, with an optional glow (macOS).
struct KaraokeLyricsText: View, Animatable {
    let words: [TimedLyrics.Word]
    let milliseconds: Double
    let dimmedOpacity: Double
    let dimmedColor: Color?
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
        let unsungColor = brightening == 0 ? dimmedColor : dimmedColor?.mix(with: LyricsPalette.text, by: brightening)
        return words.enumerated().reduce(Text(verbatim: "")) { text, item in
            let word = item.element
            let segment = Text(verbatim: word.text).customAttribute(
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
                let progress = TimedLyrics.wordProgress(startTime: word.startTime, endTime: word.endTime, at: milliseconds)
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

/// The countdown before the next sung group (macOS `LyricsInterludeDots`).
struct LyricsInterludeDots: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let gap: TimedLyrics.Interlude
    let milliseconds: Double
    let isBrowsing: Bool
    let isDuet: Bool
    var dotSize: CGFloat = 10
    var rowOpacity: Double = 1

    private func foreground(_ opacity: Double) -> Color {
        if contrast == .increased && opacity < 1 { return LyricsPalette.muted }
        return LyricsPalette.text.opacity(opacity)
    }

    var body: some View {
        let litScale: CGFloat = 1.15
        // Let the row own distance fading, as it does for unsung karaoke text.
        let idleOpacity = min(1, 0.35 / max(rowOpacity, 0.001))
        HStack(spacing: dotSize * 0.9) {
            ForEach(0..<TimedLyrics.Interlude.dotCount, id: \.self) { index in
                let isLit = gap.isDotLit(index, at: milliseconds)
                Circle()
                    .fill(foreground(isBrowsing ? 1 : idleOpacity))
                    .overlay {
                        Circle().fill(foreground(1)).opacity(isLit ? 1 : 0)
                    }
                    .frame(width: dotSize, height: dotSize)
                    .scaleEffect(isLit ? litScale : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: isLit)
            }
        }
        .padding(isDuet ? .trailing : .leading, (dotSize * (litScale - 1) / 2).rounded(.up))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("player_lyrics_interlude"))
    }
}

/// `Credit: ` followed by provider markdown; only http(s) links stay tappable (macOS `LyricsCreditRow`).
struct LyricsCreditText: View {
    let credit: AttributedString?
    let size: CGFloat
    var opacity = 1.0
    var foreground: Color = LyricsPalette.text

    var body: some View {
        if let credit {
            Text("\(Text("player_lyrics_credit_prefix"))\(Text(credit))")
                .font(.system(size: size, weight: .regular))
                .lineSpacing(3)
                .tint(foreground)
                .foregroundStyle(foreground)
                .opacity(opacity)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("lyrics.credit")
        }
    }

    nonisolated static func parse(_ markdown: String) -> AttributedString? {
        let text = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Foundation loses image attributes inside links; strip inline images before parsing.
        let withoutImages = text.replacingOccurrences(
            of: #"(?<!\\)!\[(?:\\.|[^\]\\])*\]\((?:\\.|[^()\\]|\([^()]*\))*\)"#,
            with: "", options: .regularExpression)
        var credit = (try? AttributedString(markdown: withoutImages,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(withoutImages)
        let imageRanges = credit.runs.filter { $0.imageURL != nil }.map(\.range)
        for range in imageRanges.reversed() {
            credit.removeSubrange(range)
        }
        // Provider credits may open web pages, never local files or custom URL handlers.
        for run in credit.runs {
            if let link = run.link {
                if ["http", "https"].contains(link.scheme?.lowercased() ?? "") {
                    credit[run.range].underlineStyle = .single
                } else {
                    credit[run.range].link = nil
                }
            }
        }
        return String(credit.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : credit
    }
}
