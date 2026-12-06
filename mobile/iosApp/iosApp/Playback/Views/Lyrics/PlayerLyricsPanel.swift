import SharedLogic
import SwiftUI

/// The fullscreen player's Lyrics panel: prepares the current lyric off the main actor through
/// the shared parser and shows loading, missing, invalid, plain or synced lyrics.
struct PlayerLyricsPanel: View {
    private enum Preparation {
        case ready(PreparedLyrics, credit: AttributedString?)
        case invalid
    }

    /// Identifies one prepared lyric; a new revision or source re-prepares it.
    private struct Request: Hashable {
        let trackID: String
        let revision: Int
        let source: LyricsSourceOption
    }

    private struct Result {
        let request: Request
        let preparation: Preparation
    }

    @Environment(PlaybackPreferences.self) private var preferences: PlaybackPreferences?
    @Environment(LyricsPreferences.self) private var lyricsPreferences: LyricsPreferences?
    @State private var result: Result?

    let lyrics: PlayerLyricsModel
    let playback: PlaybackModel
    @Binding var selection: LyricsAuxiliarySelection
    let isVisible: Bool
    /// Shown while idle Lyrics has collapsed the player controls.
    var showsControlsButton = false
    var onShowControls: () -> Void = {}

    @ScaledMetric(relativeTo: .title) private var mainSize: CGFloat = 28

    var body: some View {
        let request = lyrics.trackID.map {
            Request(trackID: $0, revision: lyrics.revision, source: lyricsPreferences?.preferredSource ?? .desktop)
        }
        let lyric = lyrics.lyric
        let current = result.flatMap { $0.request == request ? $0.preparation : nil }
        let auxiliary = timedLyrics.flatMap { $0.hasAuxiliaryTracks ? $0 : nil }
        let cornerButtons = (auxiliary == nil ? 0 : 1) + (showsControlsButton ? 1 : 0)
        let bottomInset = cornerButtons == 0 ? 0
            : Self.cornerButtonSize * CGFloat(cornerButtons) + Self.cornerButtonGap * CGFloat(cornerButtons - 1) + 24
        Group {
            if lyrics.isLoading {
                LyricsLoadingSkeleton()
            } else if lyric == nil || lyric?.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                message("player_lyrics_not_available")
            } else if let current {
                switch current {
                case .invalid:
                    message("player_lyrics_invalid")
                        .accessibilityIdentifier("lyrics.invalid")
                case let .ready(.plain(text), credit):
                    plain(text, credit: credit, bottomInset: bottomInset)
                case let .ready(.timed(timeline), credit):
                    TimedLyricsView(timeline: timeline, credit: credit, selection: selection, playback: playback,
                                    isVisible: isVisible, glowEnabled: preferences?.lyricsGlow ?? true,
                                    typography: LyricsTypography(main: mainSize), bottomInset: bottomInset)
                        .id(request)
                }
            } else {
                LyricsLoadingSkeleton()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {
            // The language picker floats above the show-controls button (Android corner buttons).
            VStack(alignment: .trailing, spacing: Self.cornerButtonGap) {
                if let auxiliary {
                    LyricsAuxiliaryMenuButton(timeline: auxiliary, selection: $selection)
                }
                if showsControlsButton {
                    LyricsShowControlsButton(action: onShowControls)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 8)
        }
        .task(id: lyric == nil || lyrics.isLoading ? nil : request) {
            guard let request, let lyric, !lyrics.isLoading else { return }
            let preparation = await Task.detached(priority: .userInitiated) { [lyric] in
                Self.prepare(lyric)
            }.value
            guard !Task.isCancelled else { return }
            result = Result(request: request, preparation: preparation)
        }
    }

    static let cornerButtonSize: CGFloat = 48
    static let cornerButtonGap: CGFloat = 8

    private var timedLyrics: TimedLyrics? {
        if case let .ready(.timed(timeline), _) = result?.preparation, result?.request.trackID == lyrics.trackID,
           !lyrics.isLoading, lyrics.lyric != nil {
            return timeline
        }
        return nil
    }

    private nonisolated static func prepare(_ lyric: Lyric) -> Preparation {
        do {
            return .ready(try PreparedLyrics.prepare(lyric), credit: LyricsCreditText.parse(lyric.credit))
        } catch {
            // Never log lyric text; the source and format identify the failing document.
            Log.lyrics.notice("Lyrics parse failed source=\(lyric.source, privacy: .public) format=\(lyric.format?.name ?? "untagged", privacy: .public)")
            return .invalid
        }
    }

    private func message(_ key: LocalizedStringResource) -> some View {
        Text(key)
            .font(.body)
            .foregroundStyle(.white.opacity(0.6))
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Untimed text as macOS shows it fullscreen: medium weight at 70% opacity, then the credit.
    private func plain(_ text: String, credit: AttributedString?, bottomInset: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(verbatim: text)
                    .font(.system(size: mainSize * 0.7, weight: .semibold))
                    .foregroundStyle(LyricsPalette.text.opacity(0.7))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                LyricsCreditText(credit: credit, size: LyricsTypography(main: mainSize).credit, opacity: 0.7)
            }
            .padding(.top, 8)
            .padding(.bottom, max(48, bottomInset))
        }
        .scrollIndicators(.never)
        .accessibilityIdentifier("lyrics.plain")
    }
}

/// Placeholder bars while lyrics load (Android `LyricsLoadingState`).
private struct LyricsLoadingSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach([280.0, 108, 238, 84, 264], id: \.self) { width in
                RoundedRectangle(cornerRadius: 8)
                    .fill(.white.opacity(pulse ? 0.16 : 0.08))
                    .frame(maxWidth: width, minHeight: 20, maxHeight: 20)
            }
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("player_lyrics_loading"))
        .accessibilityIdentifier("lyrics.loading")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

/// Translation and romanization picker (macOS `LyricsAuxiliaryMenu`); choosing the selected
/// option clears it. A native menu builds its items once on open; a SwiftUI `Menu` here would
/// rebuild on every lyrics progress update while an option is checked, making the open menu flicker.
struct LyricsAuxiliaryMenuButton: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let timeline: TimedLyrics
    @Binding var selection: LyricsAuxiliarySelection

    var body: some View {
        let active = timeline.hasSelection(selection)
        LibraryMenuButton(accessibilityLabel: String(localized: "player_lyrics_auxiliary_menu", locale: locale),
                          accessibilityIdentifier: "lyrics.auxiliaryMenu",
                          glyph: .init(symbol: "translate", diameter: PlayerLyricsPanel.cornerButtonSize,
                                       leadingInset: 0,
                                       foreground: active ? .black.withAlphaComponent(0.7) : .white,
                                       // Inactive matches the player's metadata overflow button.
                                       background: .white.withAlphaComponent(active ? 0.8 : 0.15),
                                       pointSize: 18),
                          items: items)
            .frame(width: PlayerLyricsPanel.cornerButtonSize, height: PlayerLyricsPanel.cornerButtonSize)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: active)
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func items() -> [LibraryMenuItem] {
        var items: [LibraryMenuItem] = []
        if !timeline.romanizationKeys.isEmpty {
            items.append(.section(timeline.romanizationKeys.map { key in
                .option(title: name(key), selected: selection.romanization == key) {
                    selection.romanization = selection.romanization == key ? nil : key
                }
            }, title: localized("player_lyrics_auxiliary_romanization")))
        }
        if !timeline.translationKeys.isEmpty {
            items.append(.section(timeline.translationKeys.map { key in
                .option(title: name(key), selected: selection.translation == key) {
                    selection.translation = selection.translation == key ? nil : key
                }
            }, title: localized("player_lyrics_auxiliary_translation")))
        }
        return items
    }

    private func localized(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }

    private func name(_ key: LyricsAuxiliaryKey) -> String {
        switch key {
        case .language(let code):
            let display = locale.localizedString(forIdentifier: code)
            return display.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code
        case .untagged(let number):
            return localized("player_lyrics_auxiliary_option_number \(number)")
        }
    }
}

/// A 48pt circle floating in the Lyrics panel's bottom corner; an active option fills it with
/// the selected surface.
private struct LyricsCornerButtonLabel: View {
    let symbol: String
    var active = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(active ? Color.black.opacity(0.7) : .white)
            .frame(width: PlayerLyricsPanel.cornerButtonSize, height: PlayerLyricsPanel.cornerButtonSize)
            // Inactive matches the player's metadata overflow button.
            .background(.white.opacity(active ? 0.8 : 0.15), in: .circle)
            .contentShape(.circle)
    }
}

/// Brings back the player controls that idle Lyrics collapsed.
private struct LyricsShowControlsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LyricsCornerButtonLabel(symbol: "chevron.up")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("player_show_controls"))
        .accessibilityIdentifier("lyrics.showControls")
    }
}
