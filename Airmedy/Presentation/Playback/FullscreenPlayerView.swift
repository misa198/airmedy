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
                        let half = content.size.width / 2
                        ZStack(alignment: .leading) {
                            FullscreenPlayerControls(player: player, windowHeight: window.size.height, artworkMenu: artworkMenu) {
                                layout.showTrackInfo(player?.snapshot.current)
                            }
                            .frame(width: half, height: content.size.height)
                            .offset(x: layout.fullscreenPanel == nil ? half / 2 : 0)
                            ForEach([MainLayoutState.Drawer.lyrics, .queue]) { panel in
                                Group {
                                    if panel == .queue {
                                        queuePanel
                                            .padding(.top, content.size.height * 0.02)
                                            .padding(.bottom, content.size.height * 0.08)
                                    } else {
                                        lyricsPanel
                                    }
                                }
                                .frame(width: half, height: content.size.height)
                                .geometryGroup()
                                .offset(x: half + (layout.fullscreenPanel == panel ? 0 : half / 2))
                                .opacity(layout.fullscreenPanel == panel ? 1 : 0)
                                .allowsHitTesting(layout.fullscreenPanel == panel)
                                .accessibilityHidden(layout.fullscreenPanel != panel)
                            }
                        }
                        .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.5),
                                   value: layout.fullscreenPanel)
                    }
                    .padding(.horizontal, 32)
                    .frame(maxWidth: 1400)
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
    @Environment(\.locale) private var locale
    @Environment(AppearanceState.self) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let player: PlaybackModel?
    let windowHeight: CGFloat
    let artworkMenu: CurrentTrackContextMenu
    let showTrackInfo: () -> Void

    private var snapshot: PlaybackSnapshot { player?.snapshot ?? PlaybackSnapshot() }
    private var isPlaying: Bool { snapshot.state == .playing }
    private var duration: Double { Double(snapshot.current?.duration ?? 0) }
    private var seekPosition: Double { player?.seekPosition ?? snapshot.position }
    private var title: String {
        guard let track = snapshot.current else { return String(localized: "player.not_playing", locale: locale) }
        return track.title.isEmpty ? URL(fileURLWithPath: track.path).lastPathComponent : track.title
    }
    private var motion: Animation? { reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.7) }

    var body: some View {
        let spacing = min(24, max(12, windowHeight * 0.025))
        FullscreenPlayerLayout(spacing: spacing + 16) {
            artwork
            controls(spacing: spacing)
        }
        .padding(.top, 16)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            HStack(spacing: 24) {
                control("player.shuffle", symbol: "shuffle", size: 20, active: snapshot.shuffle,
                        toggle: player?.shuffle)
                control("player.previous", symbol: "backward.fill", size: 24, toggle: player?.previous)
                Button { player?.toggle() } label: {
                    Circle().fill(.white)
                        .overlay {
                            PlayPauseIcon(isPlaying: isPlaying, playOffset: 1.6, pauseOffset: 1)
                                .font(.system(size: 26, weight: .medium))
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                        .frame(width: 56, height: 56)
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
                        .frame(width: 24, height: 14, alignment: .leading)
                        .frame(height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityLabel(Text(snapshot.muted ? "player.unmute" : "player.mute"))
                .accessibilityIdentifier("fullscreen.mute")
                AppSlider(value: Binding(
                    get: { snapshot.muted ? 0 : snapshot.volume }, set: { player?.volume($0) }
                ), allowsScrollWheel: true, label: "player.volume", foreground: .white)
                    .frame(height: 24)
                    .accessibilityIdentifier("fullscreen.volume")
            }
            .frame(maxWidth: 220)
        }
    }

    private var artwork: some View {
        FullscreenArtworkImage(image: player?.artwork,
                               crossfade: appearance.fullscreenArtworkCrossfade && !reduceMotion ? snapshot.crossfade : nil,
                               currentID: snapshot.current?.id)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.15), lineWidth: 1) }
        .shadow(color: .black.opacity(0.6), radius: 30, y: 24)
        .accessibilityElement()
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("fullscreen.artwork")
        .modifier(artworkMenu)
        .scaleEffect(isPlaying ? 1 : 0.8)
        .animation(motion, value: isPlaying)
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
                get: { duration > 0 ? min(1, max(0, seekPosition / duration)) : 0 },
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
            .font(.system(size: 10.5).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private func control(_ label: LocalizedStringKey, symbol: String, size: CGFloat,
                         active: Bool? = nil, toggle: (() -> Void)?) -> some View {
        Button { toggle?() } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(.white.opacity(active == false ? 0.3 : 0.8))
                .frame(minWidth: 24, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(player == nil)
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(active == true ? .isSelected : [])
    }
}

/// Starts a fixed artwork blend when the incoming track is still crossfading.
enum FullscreenArtworkBlend {
    static func duration(for crossfade: PlaybackCrossfade?, currentID: String?,
                         at now: ContinuousClock.Instant) -> Double? {
        guard let crossfade, crossfade.incomingID == currentID else { return nil }
        let remaining = crossfade.duration - crossfade.startedAt.duration(to: now) / .seconds(1)
        return remaining > 0.05 ? 4 : nil
    }
}

/// Fades in artwork that arrives during a playback crossfade.
/// Other artwork changes swap immediately.
private struct FullscreenArtworkImage: View {
    let image: NSImage?
    let crossfade: PlaybackCrossfade?
    let currentID: String?
    @State private var outgoing: Layer?
    @State private var revision = 0

    private struct Layer { let image: NSImage? }

    var body: some View {
        ZStack {
            if let outgoing {
                content(outgoing.image).transition(.identity)
            }
            content(image)
                .id(revision)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .onChange(of: image) { previous, _ in
            guard let duration = FullscreenArtworkBlend.duration(for: crossfade, currentID: currentID, at: .now) else {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    outgoing = nil
                    revision &+= 1
                }
                return
            }
            let blend = revision &+ 1
            withAnimation(.linear(duration: duration)) {
                outgoing = Layer(image: previous)
                revision = blend
            } completion: {
                if revision == blend { outgoing = nil }
            }
        }
    }

    @ViewBuilder
    private func content(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image).resizable().scaledToFill()
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        } else {
            Color.white.opacity(0.05)
                .overlay { Image(systemName: "music.note").font(.system(size: 80)).foregroundStyle(.white.opacity(0.15)) }
        }
    }
}

struct FullscreenPlayerLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(450, proposal.width ?? 450)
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
