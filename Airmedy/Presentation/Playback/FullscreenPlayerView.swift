import AppKit
import SwiftUI

struct FullscreenPlayerView: View {
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @Environment(AppearanceState.self) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("trackTable.compact") private var compact = false
    @State private var queueRevealRequest = 0
    @State private var isFullScreen = false
    @State private var auxiliaryTracks: LyricsAuxiliaryTracks?
    /// False while the presentation slide runs, so per-frame lyrics work does not compete with it.
    @State private var hasSettled = false
    let player: PlaybackModel?
    let layout: MainLayoutState
    var library: LibraryService? = nil
    var playlists: PlaylistService? = nil
    let lyrics: LyricsService?
    let lyricsSelection: LyricsAuxiliarySelection
    let close: () -> Void

    private let panelInsets = EdgeInsets(top: 0, leading: 32, bottom: 0, trailing: 16)

    var body: some View {
        let artworkMenu = CurrentTrackContextMenu(player: player, allowsFavorites: library != nil, playlists: playlists) {
            layout.destination = $0
            close()
        }
        GeometryReader { window in
            ZStack {
                SolidArtworkBackground(theme: player?.snapshot.theme)
                if appearance.fullscreenBackground == .living {
                    LivingArtworkStyleBackground(style: appearance.livingArtworkStyle, reduceMotion: reduceMotion,
                                                 artwork: player?.artwork)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                VStack(spacing: 0) {
                    header
                    GeometryReader { content in
                        let headerHeight = window.size.height - content.size.height
                        let halfWidth = content.size.width / 2
                        let inset = min(48, halfWidth * 0.07)
                        let playerWidth = min(640, halfWidth - inset)
                        let panelWidth = min(896, halfWidth - inset)
                        let lyricsWidth = panelWidth - panelInsets.leading - panelInsets.trailing
                        ZStack(alignment: .leading) {
                            FullscreenPlayerControls(player: player, windowSize: window.size, artworkMenu: artworkMenu) {
                                layout.showTrackInfo(player?.snapshot.current)
                            }
                            .padding(.bottom, headerHeight - 32)
                            .frame(width: playerWidth, height: content.size.height)
                            .frame(width: halfWidth)
                            .offset(x: layout.fullscreenPanel == nil ? halfWidth / 2 : 0)
                            ForEach([MainLayoutState.Drawer.lyrics, .queue]) { panel in
                                Group {
                                    if panel == .queue {
                                        queuePanel
                                            .padding(.vertical, content.size.height * 0.05)
                                            .padding(panelInsets)
                                    } else {
                                        lyricsPanel
                                    }
                                }
                                .padding(.trailing, FullscreenLyricAppearance.scaleInset(for: lyricsWidth))
                                .frame(width: panelWidth, height: content.size.height)
                                .frame(width: halfWidth)
                                .geometryGroup()
                                .offset(x: halfWidth + (layout.fullscreenPanel == panel ? 0 : halfWidth / 2))
                                .opacity(layout.fullscreenPanel == panel ? 1 : 0)
                                .allowsHitTesting(layout.fullscreenPanel == panel)
                                .accessibilityHidden(layout.fullscreenPanel != panel)
                            }
                        }
                        .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.5),
                                   value: layout.fullscreenPanel)
                    }
                    .padding(.horizontal, 32)
                    .frame(maxWidth: 1920)
                    .frame(maxWidth: .infinity)
                }
                .foregroundStyle(.white)
            }
        }
        .task {
            // Matches ContentView's 0.5 s presentation slide.
            if !reduceMotion {
                do { try await Task.sleep(for: .seconds(0.5)) } catch { return }
            }
            hasSettled = true
        }
        .onChange(of: layout.fullscreenPanel, initial: true) { _, panel in
            if panel == .queue { queueRevealRequest += 1 }
        }
        .environment(\.colorScheme, .dark)
        .clipped()
        .contentShape(Rectangle())
        .windowDragZone()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fullscreen.player")
        .background {
            FullScreenObserver(isFullScreen: $isFullScreen)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    private var header: some View {
        let showsLanguageMenu = layout.fullscreenPanel == .lyrics && auxiliaryTracks?.isEmpty == false
        return HStack {
            LiquidGlassIconButton(title: "common.close", systemImage: "arrow.up.right.and.arrow.down.left",
                                  size: 40, iconSize: 16, action: close)
                .environment(\.themePalette, ThemePalette(theme: .black))
                .environment(\.colorScheme, .dark)
                .help(Text("common.close"))
                .accessibilityLabel("common.close")
                .accessibilityIdentifier("fullscreen.close")
                .keyboardShortcut(.cancelAction)
                .padding(.top, isFullScreen ? 0 : 24)
                .frame(width: 160, alignment: .leading)
            Spacer(minLength: 0)
            Text("player.now_playing")
                .font(.system(size: 12, weight: .regular))
                .textCase(.uppercase)
                .tracking(2.4)
                .foregroundStyle(.white.opacity(0.4))
                .accessibilityIdentifier("fullscreen.nowPlaying")
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if showsLanguageMenu, let auxiliaryTracks {
                    LyricsAuxiliaryMenu(tracks: auxiliaryTracks, selection: lyricsSelection, immersive: true)
                        .transition(.opacity)
                }
                LiquidGlassTabGroup(selection: Binding(
                    get: { layout.fullscreenPanel },
                    set: { layout.fullscreenPanel = $0 }
                ), options: [MainLayoutState.Drawer.lyrics, .queue],
                   title: { $0 == .lyrics ? "player.lyrics" : "player.up_next" },
                   systemImage: { $0 == .lyrics ? "quote.bubble" : "list.bullet" },
                   identifier: { String(localized: $0 == .lyrics ? "player.lyrics" : "player.up_next", locale: locale) },
                   wrapsInGlass: false, buttonSize: 32, iconSize: 16)
                    .padding(4)
                    .glassEffect(in: Capsule())
                    .environment(\.themePalette, ThemePalette(theme: .black))
                    .environment(\.colorScheme, .dark)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("fullscreen.tabs")
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsLanguageMenu)
            .fixedSize()
            .frame(width: 160, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 16)
    }

    private var queuePanel: some View {
        let dark = ThemePalette(theme: palette.theme == .black ? .black : .dark,
                                accent: palette.accent, accentForeground: palette.accentForeground)
        let shape = RoundedRectangle(cornerRadius: 24)
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Label("player.up_next", systemImage: "list.bullet")
                    .font(.subheadline.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.8)
                if player?.snapshot.moodRadioActive == true { MoodRadioIndicator() }
                Spacer()
                Button { queueRevealRequest += 1 } label: {
                    Label("player.scroll_to_current", systemImage: "scope")
                        .labelStyle(.iconOnly)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(dark.muted)
                .help(Text("player.scroll_to_current"))
                .disabled(player?.tablePlayback.id == nil)
                .accessibilityIdentifier("fullscreen.queue.scrollToCurrent")
                panelClose(.queue)
                    .foregroundStyle(dark.muted)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            Rectangle().fill(dark.separator).frame(height: 1)
            if let player {
                TrackTable(tracks: player.tableQueue, model: player, library: library, compact: compact,
                           options: .constant(.init(visible: [.artist, .duration])), isQueue: true,
                           showsArtwork: false, playlists: playlists, active: layout.fullscreenPanel == .queue,
                           locateRequest: queueRevealRequest, orderRevision: player.tableQueueOrderRevision,
                           move: { track, _, next in await player.move(track.id, before: next?.id) }) { destination in
                    layout.destination = destination
                    close()
                }
            } else {
                EmptyPlaceholder(systemImage: "music.note", message: "player.queue_empty")
                    .frame(maxHeight: .infinity)
            }
        }
        .background {
            if reduceTransparency {
                shape.fill(dark.surface)
            } else {
                shape.fill(.ultraThinMaterial)
                    .overlay { shape.fill(.black.opacity(0.3)) }
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(dark.separator).allowsHitTesting(false) }
        .environment(\.themePalette, dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fullscreen.panel.queue")
    }

    private var lyricsPanel: some View {
        Group {
            if let player, let lyrics {
                LyricsPlaybackPanel(player: player, service: lyrics, selection: lyricsSelection,
                                    isVisible: hasSettled && layout.fullscreenPanel == .lyrics, immersive: true,
                                    contentInsets: panelInsets,
                                    onAuxiliaryTracksChange: { auxiliaryTracks = $0 }) { _ in }
            } else {
                Text("player.selectTrack")
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.top, 16)
        .padding(.bottom, 48)
        .environment(\.themePalette, ThemePalette(theme: .dark, accent: palette.accent,
                                                accentForeground: palette.accentForeground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fullscreen.panel.lyrics")
    }

    private func panelClose(_ panel: MainLayoutState.Drawer) -> some View {
        Button { layout.fullscreenPanel = nil } label: {
            Image(systemName: "xmark").frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("common.close")
        .accessibilityIdentifier("fullscreen.panel.close.\(panel.rawValue)")
    }
}

private struct FullscreenPlayerControls: View {
    @Environment(AppearanceState.self) private var appearance
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let player: PlaybackModel?
    let windowSize: CGSize
    let artworkMenu: CurrentTrackContextMenu
    let showTrackInfo: () -> Void

    private var snapshot: PlaybackSnapshot { player?.snapshot ?? PlaybackSnapshot() }
    private var isPlaying: Bool { snapshot.state == .playing }
    private var duration: Double { Double(snapshot.current?.duration ?? 0) }
    private var seekPosition: Double { player?.seekPosition ?? snapshot.position }
    private var progress: Double { duration > 0 ? min(1, max(0, seekPosition / duration)) : 0 }
    private var title: String {
        guard let track = snapshot.current else { return String(localized: "player.not_playing", locale: locale) }
        return track.title.isEmpty ? URL(fileURLWithPath: track.path).lastPathComponent : track.title
    }
    private var motion: Animation? { reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.7) }
    private var scale: CGFloat { FullscreenPlayerLayout.scale(for: windowSize) }

    var body: some View {
        let spacing = min(18, max(10, windowSize.height * 0.02))
        let verticalPadding = min(80, 24 + max(0, windowSize.height - 800) * 0.2)
        FullscreenPlayerLayout(spacing: spacing + 12, scale: scale) {
            artwork
            controls(spacing: spacing)
        }
        .frame(maxHeight: 900, alignment: .top)
        .padding(.vertical, verticalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func controls(spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            HStack(spacing: 16) {
                Button(action: showTrackInfo) {
                    VStack(alignment: .leading, spacing: 8) {
                        MarqueeText(text: title, font: .systemFont(ofSize: 24, weight: .semibold), color: .white, fade: true)
                        MarqueeText(text: snapshot.current?.rawArtistNames ?? "",
                                    font: .systemFont(ofSize: 16), color: .white.opacity(0.8), fade: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(snapshot.current == nil)
                .help(Text("player.track_info"))
                .accessibilityIdentifier("fullscreen.metadata")
                favorite
            }
            seekBar
                .padding(.bottom, -12)
            HStack(spacing: 24 * scale) {
                control("player.shuffle", symbol: "shuffle", size: 20, active: snapshot.shuffle,
                        toggle: player?.shuffle)
                control("player.previous", symbol: "backward.fill", size: 24, toggle: player?.previous)
                Button { player?.toggle() } label: {
                    Circle().fill(.white)
                        .overlay {
                            PlayPauseIcon(isPlaying: isPlaying, playOffset: 1.6 * scale, pauseOffset: scale)
                                .font(.system(size: 22 * scale, weight: .medium))
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                        .frame(width: 48 * scale, height: 48 * scale)
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 8)
                }
                .buttonStyle(StaticButtonStyle())
                .disabled(snapshot.current == nil)
                .accessibilityLabel(Text(isPlaying ? "player.pause" : "player.play"))
                .accessibilityIdentifier("fullscreen.playPause")
                control("player.next", symbol: "forward.fill", size: 24, toggle: player?.next)
                control("player.repeat", symbol: snapshot.repeatMode == .one ? "repeat.1" : "repeat", size: 20,
                        active: snapshot.repeatMode != .off, toggle: player?.repeatMode)
            }
            HStack(spacing: 4) {
                Button { player?.mute() } label: {
                    volumeIcon(volume: snapshot.volume, muted: snapshot.muted, filled: false)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 24 * scale, height: 14 * scale, alignment: .leading)
                        .frame(height: 24 * scale)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityLabel(Text(snapshot.muted ? "player.unmute" : "player.mute"))
                .accessibilityIdentifier("fullscreen.mute")
                AppSlider(value: Binding(
                    get: { snapshot.muted ? 0 : snapshot.volume }, set: { player?.volume($0) }
                ), allowsScrollWheel: true, label: "player.volume", foreground: .white)
                    .frame(height: 24 * scale)
                    .accessibilityIdentifier("fullscreen.volume")
            }
            .frame(maxWidth: 220 * scale)
        }
    }

    private var artworkBlend: FullscreenArtworkBlend? {
        appearance.artworkCrossfade && !reduceMotion ? player?.fullscreenArtworkBlend : nil
    }

    @ViewBuilder
    private func coverImage(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            Color.white.opacity(0.05)
                .overlay { Image(systemName: "music.note").font(.system(size: 80)).foregroundStyle(.white.opacity(0.15)) }
        }
    }

    private var cover: some View {
        coverImage(player?.artwork)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .overlay {
                if let blend = artworkBlend {
                    TimelineView(.animation) { _ in
                        coverImage(blend.previous).opacity(blend.remainingOpacity(at: .now))
                    }
                }
            }
    }

    private var artwork: some View {
        Group {
            if appearance.fullscreenArtwork == .vinyl {
                VinylArtwork(isPlaying: isPlaying, progress: progress, image: player?.artwork,
                             blend: artworkBlend)
            } else {
                cover
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.15), lineWidth: 1) }
                    .scaleEffect(isPlaying ? 1 : 0.8)
                    .animation(motion, value: isPlaying)
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 30, y: 24)
        .accessibilityElement()
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("fullscreen.artwork")
        .modifier(artworkMenu)
    }

    private var favorite: some View {
        let track = snapshot.current
        let selected = track?.isFavorite == true
        let label: LocalizedStringKey = selected ? "context_menu.remove_from_favorites" : "context_menu.add_to_favorites"
        return Button { if let id = track?.id { player?.toggleFavorite(id) } } label: {
            Image(systemName: selected ? "star.fill" : "star")
                .font(.system(size: 20)).frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(selected ? 0.7 : 0.4))
        .disabled(player?.canToggleFavorite != true)
        .opacity(track == nil ? 0.3 : 1)
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("fullscreen.favorite")
    }

    private var seekBar: some View {
        VStack(spacing: 6) {
            AppSlider(value: Binding(
                get: { progress },
                set: { player?.previewSeek($0 * duration) }
            ), label: "tray.seek", foreground: .white, onEditingChanged: { player?.editSeek($0) })
            .disabled(duration <= 0 || snapshot.current == nil)
            .accessibilityIdentifier("fullscreen.progress")
            HStack {
                Text(TrayRules.time(seekPosition))
                    .accessibilityIdentifier("fullscreen.elapsed")
                Spacer()
                Text(TrayRules.time(duration))
            }
            .font(.system(size: 10.5 * scale).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private func control(_ label: LocalizedStringKey, symbol: String, size: CGFloat,
                         active: Bool? = nil, toggle: (() -> Void)?) -> some View {
        Button { toggle?() } label: {
            Image(systemName: symbol)
                .font(.system(size: size * scale))
                .foregroundStyle(.white.opacity(active == false ? 0.3 : 0.8))
                .frame(minWidth: 24 * scale, minHeight: 32 * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(player == nil)
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(active == true ? .isSelected : [])
    }
}

struct FullscreenPlayerLayout: Layout {
    let spacing: CGFloat
    let scale: CGFloat

    static func scale(for windowSize: CGSize) -> CGFloat {
        max(1, min(1.45, windowSize.width / 1280, windowSize.height / 800))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maximumSide = min(640, 450 * scale)
        let width = min(maximumSide, proposal.width ?? maximumSide)
        let controlsHeight = subviews[1].sizeThatFits(.init(width: width, height: nil)).height
        let side = max(0, min(width, (proposal.height ?? .infinity) - controlsHeight - spacing))
        let fittedControls = subviews[1].sizeThatFits(.init(width: side, height: nil))
        return CGSize(width: side, height: side + spacing + fittedControls.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let side = bounds.width
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: .init(width: side, height: side))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + side + spacing), anchor: .topLeading,
                          proposal: .init(width: side, height: nil))
    }
}

struct SolidArtworkBackground: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let theme: ThemeColors?

    var body: some View {
        let black = palette.theme == .black
        ZStack {
            Color(white: black ? 0 : 16.0 / 255)
            Color(white: black ? 0 : 10.0 / 255).opacity(black ? 0.3 : 0.24)
            (theme.flatMap { ThemeColor($0.backdrop)?.color } ?? .clear).opacity(0.4)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 1.5), value: theme)
        .accessibilityHidden(true)
    }
}
