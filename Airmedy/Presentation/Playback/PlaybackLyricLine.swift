import SwiftUI

struct PlaybackLyricLine: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.compactPlaybackLyrics) private var compact

    let line: LyricLine
    let auxiliary: LyricsAuxiliaryTracks.Line?
    let choices: LyricsAuxiliaryChoices
    let highlighted: Bool
    let hasWordTiming: Bool
    let isBrowsing: Bool
    let time: Double
    let inactiveOpacity: Double
    var rowOpacity: Double = 1
    var immersive = false
    var glowEnabled = false

    // Desktop WebKit lays out CSS points at 96 CSS pixels per 72 points.
    private var mainFontSize: Double { immersive ? 40 : 19.0 * 96 / 72 }
    private var secondaryFontSize: Double { immersive ? 24 : 14.0 * 96 / 72 }
    private var fontScale: Double { immersive ? 1 : compact ? 0.94 : 1.08 }

    private func lyricsMotion(duration: Double) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: duration)
    }

    var body: some View {
        let alignment: HorizontalAlignment = line.isDuet ? .trailing : .leading
        let fontSize = line.isBG ? secondaryFontSize : mainFontSize
        let romanizationFont = Font.system(size: fontSize * 0.5 * fontScale, weight: .regular)
        let sublineFont = Font.system(size: immersive ? 24 : max(fontSize * 0.5, 12) * fontScale,
                                   weight: immersive ? .semibold : .regular)
        let opacity = highlighted || isBrowsing || (immersive && contrast != .increased) ? 1.0 : inactiveOpacity
        let emphasisAnimation = lyricsMotion(duration: immersive ? 0.32 : 0.23)
        let increasedContrast = contrast == .increased
        let romanization = auxiliary?.romanization(for: choices)
        let aligned = romanization?.alignedWords ?? []
        let hasAlignedRomanization = aligned.count == line.words.count && aligned.contains { !$0.isEmpty }
        return VStack(alignment: alignment, spacing: 4) {
            Group {
                if hasAlignedRomanization, let romanization {
                    RomanizedLyricsLayout(trailing: line.isDuet) {
                        ForEach(line.words.indices, id: \.self) { index in
                            let original = line.words[index]
                            let word = LyricWord(startTime: original.startTime, endTime: original.endTime,
                                                 word: original.word.trimmingCharacters(in: .whitespaces))
                            let pronunciation = LyricWord(startTime: word.startTime, endTime: word.endTime,
                                                          word: aligned[index].isEmpty ? "\u{00A0}" : aligned[index])
                            VStack(alignment: .leading, spacing: 2) {
                                lyricText([word], highlighted: highlighted, time: time, inactiveOpacity: inactiveOpacity, rowOpacity: rowOpacity)
                                lyricText([pronunciation], highlighted: highlighted, time: time, inactiveOpacity: inactiveOpacity, rowOpacity: rowOpacity)
                                    .font(romanizationFont)
                                    .opacity(immersive ? 0.8 : 1)
                            }
                            .padding(.trailing, original.word.last?.isWhitespace == true ? fontSize / 4 : 0)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "\(line.words.map(\.word).joined()), \(romanization.text)"))
                } else {
                    lyricText(line.words, highlighted: highlighted, time: time, inactiveOpacity: inactiveOpacity, rowOpacity: rowOpacity)
                }
                if let romanization, !hasAlignedRomanization {
                    Text(verbatim: romanization.text)
                        .font(romanizationFont)
                        .opacity(immersive ? 0.8 : 1)
                }
            }
            .font(.system(size: fontSize * fontScale, weight: !immersive && line.isBG ? .regular : .semibold))
            .lineSpacing(3)
            .transition(.identity)
            .modifier(LyricEmphasis(foreground: palette.text, dimmed: palette.muted,
                                    increasedContrast: increasedContrast, opacity: opacity))
            .animation(emphasisAnimation, value: isBrowsing)
            .animation(highlighted && hasWordTiming ? nil : emphasisAnimation, value: opacity)
            if let translation = auxiliary?.translation(for: choices) {
                AuxiliaryLyricText(text: translation, opacity: opacity, increasedContrast: increasedContrast,
                                   animation: emphasisAnimation, immersive: immersive)
                    .font(sublineFont)
            }
        }
        .multilineTextAlignment(line.isDuet ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: line.isDuet ? .trailing : .leading)
    }

    @ViewBuilder
    private func lyricText(_ words: [LyricWord], highlighted: Bool, time: Double, inactiveOpacity: Double, rowOpacity: Double) -> some View {
        if (immersive || highlighted) && hasWordTiming {
            let usesRowOpacity = immersive && contrast != .increased
            KaraokeLyricsText(words: words, milliseconds: time,
                              dimmedOpacity: usesRowOpacity || highlighted ? inactiveOpacity : 1,
                              dimmedColor: highlighted && contrast == .increased
                                ? LyricEmphasis.contrastColor(foreground: palette.text, dimmed: palette.muted, opacity: inactiveOpacity)
                                : nil,
                              foreground: palette.text, dimming: isBrowsing ? 0 : 1,
                              rowOpacity: usesRowOpacity ? rowOpacity : nil,
                              glowEnabled: immersive && glowEnabled && !isBrowsing && !reduceMotion && contrast != .increased)
        } else {
            Text(verbatim: words.map(\.word).joined())
        }
    }
}

struct AuxiliaryLyricText: View {
    @Environment(\.themePalette) private var palette

    let text: String
    let opacity: Double
    let increasedContrast: Bool
    let animation: Animation?
    var immersive = false

    var body: some View {
        let foreground = increasedContrast ? palette.muted.mix(with: palette.text, by: 0.5) : palette.text
        let emphasis = immersive && !increasedContrast ? 0.8 : increasedContrast ? opacity : 0.5 + opacity * 0.25
        Text(verbatim: text)
            .lineSpacing(2)
            .modifier(LyricEmphasis(foreground: foreground, dimmed: palette.muted,
                                    increasedContrast: increasedContrast, opacity: emphasis))
            .animation(animation, value: opacity)
    }
}

struct LyricEmphasis: ViewModifier, Animatable {
    let foreground: Color
    let dimmed: Color
    let increasedContrast: Bool
    var opacity: Double

    var animatableData: Double {
        get { opacity }
        set { opacity = newValue }
    }

    func body(content: Content) -> some View {
        content
            .foregroundStyle(increasedContrast ? Self.contrastColor(foreground: foreground, dimmed: dimmed, opacity: opacity) : foreground)
            .opacity(increasedContrast ? 1 : opacity)
    }

    static func contrastColor(foreground: Color, dimmed: Color, opacity: Double) -> Color {
        dimmed.mix(with: foreground, by: (opacity - 0.4) / 0.6)
    }
}
