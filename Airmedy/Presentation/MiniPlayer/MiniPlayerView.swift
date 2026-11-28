import SwiftUI

struct MiniPlayerView: View {
    let player: PlaybackModel
    let layout: MiniPlayerLayout
    let lyrics: LyricsService?
    let library: LibraryService?
    let playlists: PlaylistService?
    let selectPanel: (MiniPlayerLayout.Panel) -> Void
    let closePanel: () -> Void
    let close: () -> Void
    @State private var lyricsSelection = LyricsAuxiliarySelection()
    @State private var lyricsPreparation = PlaybackLyricsPreparation()
    @State private var languageMenuOpen = false
    let togglePin: () -> Void
    @Environment(AppearanceState.self) private var appearance
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func lyricsLanguageMenu(for request: PlaybackLyricsPreparation.Request?) -> LyricsAuxiliaryMenu? {
        guard layout.panelOpen, layout.selectedPanel == .lyrics,
              let auxiliaryTracks = lyricsPreparation.result(for: request)?.prepared?.auxiliary,
              !auxiliaryTracks.isEmpty else { return nil }
        return LyricsAuxiliaryMenu(tracks: auxiliaryTracks, selection: lyricsSelection,
                                   glassPresentation: $languageMenuOpen)
    }

    var body: some View {
        let request = PlaybackLyricsPreparation.Request(player.snapshot)
        let languageMenu = lyricsLanguageMenu(for: request)
        GeometryReader { geometry in
            let panelHeight = layout.displayedPanelHeight(in: geometry.size)
            let showsLyrics = layout.showsLyricsBackground(at: panelHeight) && lyrics != nil
            let isOpeningLyrics = layout.panelOpen && !layout.hasReachedLyricsHeight(panelHeight)
            let contentHeight = layout.panelViewportHeight(at: panelHeight)
            VStack(spacing: 0) {
                MiniPlayerMainControl(player: player, mode: layout.displayedControlMode(in: geometry.size),
                                      showsTransition: layout.showsControlTransition(in: geometry.size),
                                      size: geometry.size, isPinned: layout.isPinned,
                                      panel: layout.panelOpen ? layout.selectedPanel : nil,
                                      lyricsLanguageMenu: languageMenu,
                                      languageMenuOpen: languageMenu != nil && languageMenuOpen,
                                      selectPanel: selectPanel, close: close, togglePin: togglePin)
                    .modifier(CurrentTrackContextMenu(player: player, allowsFavorites: library != nil, playlists: playlists,
                                                      showsMainWindowActions: false, open: nil))
                // The panel region follows the native window resize.
                ZStack(alignment: .top) {
                    if layout.selectedPanel == .queue, contentHeight > 0 {
                        VStack(spacing: 0) {
                            Rectangle().fill(palette.separator).frame(height: 1)
                            QueueDrawer(player: player, library: library, playlists: playlists,
                                        open: nil, close: closePanel, isMiniPlayer: true)
                                .frame(height: max(0, contentHeight - 1))
                        }
                        .opacity(min(1, panelHeight / 200))
                        .transition(.opacity)
                        .zIndex(1)
                    }
                    if layout.selectedPanel == .lyrics, let lyrics {
                        lyricsPanel(service: lyrics, height: contentHeight,
                                    isOpening: isOpeningLyrics, isVisible: layout.panelOpen || showsLyrics)
                            .frame(maxWidth: .infinity)
                            .background(alignment: .top) {
                                lyricsBackground.frame(height: showsLyrics ? contentHeight : 0)
                            }
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: panelHeight, alignment: .top)
                .clipped()
                .accessibilityElement(children: .contain)
                .accessibilityHidden(!layout.panelOpen)
                .accessibilityIdentifier("miniPlayer.panel")
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .background(palette.background)
        }
        .task(id: request) {
            guard let request, let lyrics else { return }
            await lyricsPreparation.prepare(request, using: lyrics)
        }
        .alert("common.error", isPresented: Binding(
            get: { player.errorMessage != nil },
            set: { if !$0 { player.errorMessage = nil } }
        )) {
            Button("common.ok") { player.errorMessage = nil }
        } message: {
            Text(player.errorMessage ?? "")
        }
    }

    private func lyricsPanel(service: LyricsService, height: CGFloat, isOpening: Bool, isVisible: Bool) -> some View {
        let lyricsPalette = palette.theme == .light
            ? ThemePalette(theme: .dark, accent: palette.accent, accentForeground: palette.accentForeground)
            : palette
        return LyricsPlaybackPanel(player: player, service: service, selection: lyricsSelection,
                                   isVisible: isVisible, preloadedLyrics: lyricsPreparation) { _ in EmptyView() }
            .environment(\.compactPlaybackLyrics, true)
            .environment(\.stagesPlaybackLyrics, isOpening)
            .environment(\.themePalette, lyricsPalette)
            .environment(\.colorScheme, .dark)
            .foregroundStyle(lyricsPalette.text)
            .frame(height: height)
            .allowsHitTesting(layout.panelOpen)
    }

    private var lyricsBackground: some View {
        let playback = player.snapshot
        return ZStack {
            SolidArtworkBackground(theme: playback.theme)
            if appearance.lyricsBackground == .living {
                LivingArtworkStyleBackground(style: appearance.livingArtworkStyle, reduceMotion: reduceMotion,
                                             artwork: player.artwork)
                    .overlay { Color.black.opacity(0.45) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
