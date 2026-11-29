import SwiftUI

struct ContentView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var layout: MainLayoutState
    @State private var drawerLayers: [DrawerLayer] = []
    @FocusState private var fullscreenButtonFocused: Bool
    @State private var dragStartWidth: CGFloat?
    @Binding private var pendingSettings: SettingsCategory?
    let library: LibraryService?
    let analysis: AnalysisService?
    let analytics: AnalyticsService?
    let lastFm: LastFmService?
    let lyricsPlugins: LyricsPluginService?
    let artistArtworkPlugins: ArtistArtworkPluginService?
    let lyrics: LyricsService?
    let lyricsSelection: LyricsAuxiliarySelection
    let playlists: PlaylistService?
    let search: SearchService?
    let pairing: PairingService?
    let mobileSync: MobileLibrarySyncService?
    let dataDirectory: URL?
    @State private var pairingPrompt: PairingPromptModel?
    private let preferences: UserDefaults
    @State private var player: PlaybackModel?
    // Like the desktop search store, the query and results survive navigating away.
    @State private var searchModel = SearchModel()
    @State private var playlistBrowser = PlaylistBrowserModel()
    @State private var trackScrollPosition = LibraryScrollPosition<Track.ID>()
    @State private var albumGridScrollPosition = LibraryScrollPosition<Album.ID>()
    @State private var albumListScrollPosition = LibraryScrollPosition<Album.ID>()
    @State private var playlistDeleteError: String?
    @AppStorage("playlists.favoritesPinned") private var favoritesPinned = true
    @AppStorage("albums.viewMode") private var albumsViewMode = "grid"

    init(preferences: UserDefaults = .standard, library: LibraryService? = nil, analysis: AnalysisService? = nil,
         analytics: AnalyticsService? = nil,
         playback: PlaybackService? = nil, lastFm: LastFmService? = nil,
         lyricsPlugins: LyricsPluginService? = nil, lyrics: LyricsService? = nil,
         artistArtworkPlugins: ArtistArtworkPluginService? = nil,
         lyricsSelection: LyricsAuxiliarySelection = LyricsAuxiliarySelection(), playlists: PlaylistService? = nil,
         search: SearchService? = nil, pairing: PairingService? = nil, mobileSync: MobileLibrarySyncService? = nil,
         dataDirectory: URL? = nil, pendingSettings: Binding<SettingsCategory?> = .constant(nil)) {
        _pendingSettings = pendingSettings
        self.pairing = pairing
        self.mobileSync = mobileSync
        self.dataDirectory = dataDirectory
        _pairingPrompt = State(initialValue: pairing.map(PairingPromptModel.init(pairing:)))
        self.lastFm = lastFm
        self.lyricsPlugins = lyricsPlugins
        self.artistArtworkPlugins = artistArtworkPlugins
        self.lyrics = lyrics
        self.lyricsSelection = lyricsSelection
        self.library = library
        self.analysis = analysis
        self.analytics = analytics
        self.playlists = playlists
        self.search = search
        self.preferences = preferences
        _player = State(initialValue: playback.map { PlaybackModel(service: $0, library: library, canFindLyrics: lyrics != nil) })
        _layout = State(initialValue: MainLayoutState(preferences: preferences))
        _favoritesPinned = AppStorage(wrappedValue: true, "playlists.favoritesPinned", store: preferences)
        _albumsViewMode = AppStorage(wrappedValue: "grid", "albums.viewMode", store: preferences)
    }

    var body: some View {
        let artworkMenu = CurrentTrackContextMenu(player: player, allowsFavorites: library != nil, playlists: playlists) {
            layout.destination = $0
        }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SidebarView(selection: $layout.destination, shuffleLibrary: { player?.shuffleLibrary() },
                            pinnedPlaylists: playlistBrowser.pinned(favoritesPinned: favoritesPinned),
                            createPlaylist: playlists.map { _ in { playlistBrowser.dialog = .create } },
                            playlistActions: { playlist in
                                guard let player, let playlists else { return [] }
                                return playlistMenuItems(playlist, player: player, playlists: playlists,
                                                         browser: playlistBrowser, favoritesPinned: $favoritesPinned,
                                                         locale: locale)
                            })
                    .defaultAppStorage(preferences)
                    .frame(width: layout.sidebarWidth)
                    .windowDragZone()
                    .accessibilityIdentifier("layout.sidebar")

                sidebarDivider

                ZStack {
                    if layout.keepsAlbumsBrowser, let library, let player {
                        let active = layout.destination == .albums
                        AlbumsView(library: library, player: player, playlists: playlists,
                                   destination: $layout.destination, active: active,
                                   gridScrollPosition: albumGridScrollPosition, listScrollPosition: albumListScrollPosition)
                            .defaultAppStorage(preferences)
                            .opacity(active ? 1 : 0)
                            .allowsHitTesting(active)
                            .disabled(!active)
                            .accessibilityHidden(!active)
                    }
                    destinationContent
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.background)
                    .windowDragZone()
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("layout.content")
                    .modifier(DrawerContentInset(width: drawerLayers.isEmpty ? 0 : LayoutDrawer.width,
                                                 interpolatesLayout: interpolatesDrawerLayout))
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .trailing) { drawers }

            PlayerFooterPlaceholder(player: player, selectedPanel: layout.drawer, toggle: layout.toggleDrawer,
                                    openTrackInfo: layout.showTrackInfo, openFullscreen: { layout.isFullscreenPlayerOpen = true },
                                    fullscreenFocused: $fullscreenButtonFocused, artworkMenu: artworkMenu)
        }
        .disabled(layout.isFullscreenPlayerOpen)
        .accessibilityHidden(layout.isFullscreenPlayerOpen)
        .overlay {
            ZStack {
                if layout.isFullscreenPlayerOpen {
                    FullscreenPlayerView(player: player, layout: layout, library: library, playlists: playlists,
                                         lyrics: lyrics, lyricsSelection: lyricsSelection) {
                        layout.isFullscreenPlayerOpen = false
                    }
                    // No compositing group: flattening the Metal background, materials and blurred lyrics
                    // offscreen every frame drops the slide's frame rate; a move only translates layers.
                    // Keep asynchronously loaded lyrics in the moving overlay's geometry.
                    .geometryGroup()
                    .transition(reduceMotion ? .identity : .move(edge: .bottom))
                    .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .timingCurve(0.6, 0, 0.4, 1, duration: 0.5),
                       value: layout.isFullscreenPlayerOpen)
        }
        .clipped()
        .environment(\.openTrackInfo, OpenTrackInfoAction(id: ObjectIdentifier(layout)) { layout.showTrackInfo($0) })
        .environment(\.createPlaylistFromTracks, CreatePlaylistFromTracksAction(id: ObjectIdentifier(playlistBrowser)) {
            playlistBrowser.dialog = .createFromTracks($0)
        })
        .onChange(of: drawerSelection, initial: true) { _, selection in
            // Defer hidden drawer layout changes until fullscreen closes.
            guard !layout.isFullscreenPlayerOpen else { return }
            presentDrawer(selection)
        }
        .onChange(of: layout.isFullscreenPlayerOpen) { _, open in
            guard !open else { return }
            fullscreenButtonFocused = true
            presentDrawer(drawerSelection)
        }
        .sheet(item: Binding(get: { player?.findLyricsTrack }, set: { player?.findLyricsTrack = $0 })) { track in
            if let lyrics, let player {
                FindLyricsModal(track: track, service: lyrics, player: player)
                    .defaultAppStorage(preferences)
                    .environment(\.locale, locale)
            }
        }
        .onChange(of: player?.editMetadataTrack) { _, track in
            guard let track else {
                layout.cancelMetadataEdit()
                return
            }
            layout.requestMetadataEdit(track)
            guard layout.isFullscreenPlayerOpen else { return }
            withAnimation(reduceMotion ? nil : .timingCurve(0.6, 0, 0.4, 1, duration: 0.5), completionCriteria: .removed) {
                layout.isFullscreenPlayerOpen = false
            } completion: {
                layout.completeMetadataEditPresentation()
            }
        }
        .sheet(item: $layout.metadataEditTrack, onDismiss: { player?.editMetadataTrack = nil }) { track in
            if let library {
                MetadataEditModal(track: track, library: library)
                    .environment(\.locale, locale)
            }
        }
        .focusedSceneValue(\.mainLayout, layout)
        .task { await pairingPrompt?.observe() }
        .sheet(item: Binding(get: { pairingPrompt?.request }, set: { if $0 == nil { pairingPrompt?.respond(false) } })) { request in
            if let pairingPrompt {
                PairingRequestModal(request: request, model: pairingPrompt)
                    .environment(\.locale, locale)
            }
        }
        .task(id: playlistBrowser.retry) {
            if let playlists { await playlistBrowser.observe(playlists) }
        }
        .task(id: playlistBrowser.exportRequest) {
            if let request = playlistBrowser.exportRequest, let playlists {
                await playlistBrowser.export(request, with: playlists)
            }
        }
        .alert("context_menu.export_playlist", isPresented: Binding(
            get: { playlistBrowser.exportError != nil },
            set: { if !$0 { playlistBrowser.exportError = nil } }
        )) {
            Button("common.ok", role: .cancel) { playlistBrowser.exportError = nil }
        } message: {
            Text(verbatim: playlistBrowser.exportError ?? "")
        }
        .sheet(item: $playlistBrowser.dialog) { dialog in
            if let playlists, case .createSmart = dialog {
                SmartPlaylistCreationView(playlists: playlists, analysis: analysis, locale: locale) { created in
                    layout.destination = .playlist(created.id)
                }
                .environment(\.locale, locale)
            } else if let playlists, case .editSmart(let playlist) = dialog {
                SmartPlaylistCreationView(playlists: playlists, analysis: analysis, editing: playlist, locale: locale) { _ in }
                    .environment(\.locale, locale)
            } else if let playlists, let library {
                PlaylistDialog(dialog: dialog, playlists: playlists, library: library) { created in
                    if let created { layout.destination = .playlist(created.id) }
                }
                .environment(\.locale, locale)
            }
        }
        .alert("sidebar.delete_playlist_title", isPresented: Binding(
            get: { playlistBrowser.playlistToDelete != nil },
            set: { if !$0 { playlistBrowser.playlistToDelete = nil } }
        ), presenting: playlistBrowser.playlistToDelete) { playlist in
            Button("sidebar.delete", role: .destructive) {
                Task {
                    do {
                        try await playlists?.delete(id: playlist.id)
                        if layout.destination == .playlist(playlist.id) { layout.destination = .allPlaylists }
                    } catch { playlistDeleteError = error.localizedDescription }
                }
            }
            Button("common.cancel", role: .cancel) { }
        } message: { _ in
            Text("sidebar.delete_playlist_message")
        }
        .alert("common.error", isPresented: Binding(
            get: { playlistDeleteError != nil },
            set: { if !$0 { playlistDeleteError = nil } }
        )) {
            Button("common.ok") { playlistDeleteError = nil }
        } message: {
            Text(playlistDeleteError ?? "")
        }
        .playerShortcuts { shortcut in
            switch shortcut {
            case .togglePlayPause: player?.toggle()
            case .next: player?.next()
            case .previous: player?.previous()
            case .fastForward: player?.fastForward()
            case .rewind: player?.rewind()
            case .volumeUp: player?.volumeUp()
            case .volumeDown: player?.volumeDown()
            case .toggleMute: player?.mute()
            case .toggleShuffle: player?.shuffle()
            case .cycleRepeat: player?.repeatMode()
            case .search: layout.destination = .search
            }
        }
        .onAppear {
            player?.start()
            if let category = pendingSettings {
                layout.showSettings(category)
                pendingSettings = nil
            }
        }
        .background(palette.background)
        .alert("common.error", isPresented: Binding(
            get: { player?.errorMessage != nil },
            set: { if !$0 { player?.errorMessage = nil } }
        )) {
            Button("common.ok") { player?.errorMessage = nil }
        } message: {
            Text(player?.errorMessage ?? "")
        }
        .ignoresSafeArea(.container, edges: .top)
        .onDisappear {
            layout.cancelMetadataEdit()
            player?.editMetadataTrack = nil
            player?.stop()
            if dragStartWidth != nil {
                layout.saveSidebarWidth()
                dragStartWidth = nil
            }
        }
    }

    private struct DrawerSelection: Equatable {
        let panel: MainLayoutState.Drawer
        let track: Track?
    }

    private struct DrawerLayer: Identifiable {
        let id = UUID()
        let slidesIn: Bool
        var selection: DrawerSelection
    }

    private var interpolatesDrawerLayout: Bool {
        switch layout.destination {
        case .home, .search, .recentlyAdded, .allPlaylists: false
        case .albums: albumsViewMode == "list"
        default: true
        }
    }

    private var drawerSelection: DrawerSelection? {
        layout.drawer.map { DrawerSelection(panel: $0, track: layout.trackInfoTrack) }
    }

    @ViewBuilder
    private var drawers: some View {
        if !drawerLayers.isEmpty {
            ZStack(alignment: .trailing) {
                ForEach(Array(drawerLayers.enumerated()), id: \.element.id) { index, layer in
                    let active = layer.id == drawerLayers.last?.id
                    LayoutDrawer(panel: layer.selection.panel, close: layout.closeDrawer, player: player,
                                 trackInfoTrack: layer.selection.track, library: library, playlists: playlists,
                                 lyrics: lyrics, lyricsSelection: lyricsSelection,
                                 isVisible: active && layout.drawer == layer.selection.panel
                                     && !layout.isFullscreenPlayerOpen,
                                 open: { layout.destination = $0 })
                        .windowDragZone(height: 16)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("layout.drawer")
                        .allowsHitTesting(active)
                        .disabled(!active)
                        .accessibilityHidden(!active)
                        .compositingGroup()
                        // Keep late-loading artwork and metadata in the moving panel's geometry.
                        .geometryGroup()
                        .transition(layer.slidesIn ? .asymmetric(insertion: .offset(x: LayoutDrawer.width),
                                                                 removal: .identity) : .identity)
                        .zIndex(Double(index))
                }
            }
            .geometryGroup()
            .transition(reduceMotion ? .identity : .offset(x: LayoutDrawer.width))
        }
    }

    private func presentDrawer(_ selection: DrawerSelection?) {
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.3)
        guard let selection else {
            withAnimation(animation) { drawerLayers.removeAll() }
            return
        }
        if let last = drawerLayers.indices.last, drawerLayers[last].selection.panel == selection.panel {
            drawerLayers[last].selection = selection
            return
        }

        let layer = DrawerLayer(slidesIn: !reduceMotion && !drawerLayers.isEmpty, selection: selection)
        withAnimation(animation, completionCriteria: .removed) {
            if reduceMotion { drawerLayers = [layer] }
            else { drawerLayers.append(layer) }
        } completion: {
            // A newer opening can still need the layers beneath it.
            guard drawerLayers.last?.id == layer.id else { return }
            drawerLayers.removeFirst(drawerLayers.count - 1)
        }
    }

    @ViewBuilder
    private var destinationContent: some View {
        if layout.destination == .settings {
            SettingsView(library: library, analysis: analysis, player: player, lastFm: lastFm,
                         lyricsPlugins: lyricsPlugins, lyrics: lyrics, artistArtworkPlugins: artistArtworkPlugins,
                         pairing: pairing, mobileSync: mobileSync,
                         playlists: playlists, dataDirectory: dataDirectory, initialCategory: layout.settingsCategory)
                .id(layout.settingsRequest)
        } else if layout.destination == .home, let library, let player {
            HomeView(library: library, player: player, playlists: playlists, analytics: analytics, pairing: pairing,
                     open: { layout.destination = $0 }, openLibrarySettings: { layout.showSettings(.library) })
        } else if layout.destination == .search, let search, let library, let player {
            SearchView(model: searchModel, search: search, library: library, player: player,
                       playlists: playlists, open: { layout.destination = $0 })
        } else if layout.destination == .tracks, let player {
            PlaybackTrackList(destination: $layout.destination, model: player, library: library, playlists: playlists,
                              scrollPosition: trackScrollPosition)
        } else if layout.destination == .recentlyAdded, let player {
            RecentlyAddedView(destination: $layout.destination, model: player, library: library, playlists: playlists)
        } else if layout.destination == .albums, library != nil, player != nil {
            EmptyView()
        } else if layout.destination == .allPlaylists, let playlists, let library, let player {
            PlaylistsView(browser: playlistBrowser, playlists: playlists, library: library, player: player,
                          favoritesPinned: $favoritesPinned, destination: $layout.destination)
        } else if case .playlist(let id) = layout.destination, let playlists, let library, let player {
            PlaylistDetailView(playlistID: id, playlists: playlists, library: library, player: player,
                               browser: playlistBrowser, favoritesPinned: $favoritesPinned, destination: $layout.destination)
                .id(id)
                .defaultAppStorage(preferences)
        } else if layout.destination.sidebarSelection == .artists {
            entityExplorer(.artists)
        } else if layout.destination.sidebarSelection == .genres {
            entityExplorer(.genres)
        } else if layout.destination.sidebarSelection == .composers {
            entityExplorer(.composers)
        } else if case .album(let id, let name) = layout.destination, let library, let player {
            AlbumDetailView(albumID: id, name: name, destination: $layout.destination,
                            model: player, library: library, playlists: playlists,
                            goBack: layout.goBackFromDetail)
                .id(id)
                .defaultAppStorage(preferences)
        } else {
            NavigationPlaceholder(destination: layout.destination)
        }
    }

    private func entityExplorer(_ kind: LibraryEntityKind) -> some View {
        let selected = layout.destination.selectedEntity
        return EntityExplorerView(kind: kind, library: library, selectedID: selected?.id,
                                  select: { id, name in layout.destination = kind.destination(id: id, name: name) }) {
            if let selected, let library, let player {
                EntityDetailView(kind: kind, id: selected.id, name: selected.name, model: player,
                                 library: library, playlists: playlists,
                                 open: { layout.destination = $0 })
                    .id(selected.id)
                    .defaultAppStorage(preferences)
            } else {
                EmptyPlaceholder(systemImage: kind.symbol, message: "library.select_item")
            }
        }
    }

    private var sidebarDivider: some View {
        Rectangle()
            .fill(palette.separator)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in
                                if dragStartWidth == nil { dragStartWidth = layout.sidebarWidth }
                                layout.resizeSidebar(to: (dragStartWidth ?? layout.sidebarWidth) + value.translation.width)
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                                layout.saveSidebarWidth()
                            }
                    )
            }
            .accessibilityLabel(Text("layout.sidebar"))
            .accessibilityValue(Text(layout.sidebarWidth, format: .number.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: layout.resizeSidebar(to: layout.sidebarWidth + 10)
                case .decrement: layout.resizeSidebar(to: layout.sidebarWidth - 10)
                @unknown default: return
                }
                layout.saveSidebarWidth()
            }
            .accessibilityIdentifier("layout.sidebarDivider")
    }
}

private struct LayoutDrawer: View {
    static let width: CGFloat = 320

    @Environment(\.themePalette) private var palette
    let panel: MainLayoutState.Drawer
    let close: () -> Void
    let player: PlaybackModel?
    let trackInfoTrack: Track?
    let library: LibraryService?
    let playlists: PlaylistService?
    let lyrics: LyricsService?
    let lyricsSelection: LyricsAuxiliarySelection
    let isVisible: Bool
    let open: (SidebarDestination) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(palette.separator).frame(width: 1)
            if panel == .queue, let player {
                QueueDrawer(player: player, library: library, playlists: playlists, open: open, close: close)
            } else if panel == .lyrics, let player, let lyrics {
                LyricsPlaybackPanel(player: player, service: lyrics, selection: lyricsSelection,
                                    isVisible: isVisible) { menu in
                    DrawerHeader(panel: panel, close: close) {
                        if let menu { menu }
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 0) {
                    DrawerHeader(panel: panel, close: close)
                    if panel == .trackInfo, let trackInfoTrack {
                        TrackInfoSelection(track: trackInfoTrack, library: library)
                    } else {
                        Spacer()
                        Text(panel.title).foregroundStyle(palette.muted)
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(width: Self.width)
        .background(palette.background)
        .contentShape(Rectangle())
    }
}

struct DrawerHeader<Trailing: View>: View {
    @Environment(\.themePalette) private var palette
    let panel: MainLayoutState.Drawer
    var count: Int?
    var moodRadioActive = false
    let close: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: panel.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text(panel.title).font(.system(size: 14, weight: .semibold))
            if moodRadioActive {
                MoodRadioIndicator()
            } else if let count {
                Text("(\(count, format: .number))")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .accessibilityIdentifier("queue.count")
            }
            Spacer()
            trailing()
            Button(action: close) {
                Label("common.close", systemImage: "xmark")
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(palette.muted)
            .help(Text("common.close"))
            .accessibilityIdentifier("layout.closeDrawer")
        }
        .frame(height: 28)
        .padding(.horizontal, 16)
        .padding(.top, 27)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.separator.opacity(0.5))
                .frame(height: 1)
                .allowsHitTesting(false)
        }
    }
}

extension DrawerHeader where Trailing == EmptyView {
    init(panel: MainLayoutState.Drawer, close: @escaping () -> Void) {
        self.init(panel: panel, close: close) { EmptyView() }
    }
}

private struct PlayerFooterPlaceholder: View {
    @Environment(\.showMiniPlayer) private var showMiniPlayer
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    let player: PlaybackModel?
    let selectedPanel: MainLayoutState.Drawer?
    let toggle: (MainLayoutState.Drawer) -> Void
    let openTrackInfo: (Track?) -> Void
    let openFullscreen: () -> Void
    var fullscreenFocused: FocusState<Bool>.Binding
    let artworkMenu: CurrentTrackContextMenu

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 24) {
            HStack(spacing: 12) {
                FooterArtwork(image: player?.artwork) { openTrackInfo(player?.snapshot.current) }
                    .disabled(player?.snapshot.current == nil)
                    .modifier(artworkMenu)
                VStack(alignment: .leading, spacing: 4) {
                    MarqueeText(
                        text: player?.snapshot.current?.title
                            ?? String(localized: LocalizedStringResource("layout.player", locale: locale)),
                        font: .systemFont(ofSize: 14, weight: .medium),
                        color: palette.text,
                        fade: true
                    )
                    MarqueeText(
                        text: player?.snapshot.current?.rawArtistNames
                            ?? String(localized: LocalizedStringResource("player.selectTrack", locale: locale)),
                        font: .systemFont(ofSize: 12),
                        color: palette.text.opacity(0.6),
                        fade: true
                    )
                }
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                FooterFavoriteButton(player: player)
                    .padding(.leading, -4)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 4) {
                HStack(spacing: 20) {
                    control("player.shuffle", symbol: "shuffle", active: player?.snapshot.shuffle == true, size: 16, inactiveOpacity: 0.6) { player?.shuffle() }
                    control("player.previous", symbol: "backward.fill", size: 18) { player?.previous() }
                    Button { player?.toggle() } label: {
                        PlayPauseIcon(isPlaying: player?.snapshot.state == .playing)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(palette.accentForeground)
                            .frame(width: 32, height: 32)
                            .background(Color.accentColor, in: Circle())
                    }
                    .buttonStyle(StaticButtonStyle())
                    .accessibilityLabel(Text(player?.snapshot.state == .playing ? "player.pause" : "player.play"))
                    .accessibilityIdentifier("player.playPause")
                    control("player.next", symbol: "forward.fill", size: 18) { player?.next() }
                    control("player.repeat", symbol: player?.snapshot.repeatMode == .one ? "repeat.1" : "repeat",
                            active: player?.snapshot.repeatMode != .off, size: 16, inactiveOpacity: 0.6) { player?.repeatMode() }
                }
                HStack(spacing: 8) {
                    Text(time(player?.seekPosition ?? 0))
                        .frame(width: 32, alignment: .trailing)
                    AppSlider(value: Binding(
                        get: { guard let player, let duration = player.snapshot.current?.duration, duration > 0 else { return 0 }
                            return min(1, max(0, player.seekPosition / Double(duration))) },
                        set: { guard let player, let duration = player.snapshot.current?.duration, duration > 0 else { return }
                            player.previewSeek($0 * Double(duration)) }
                    ), onEditingChanged: { player?.editSeek($0) })
                        .accessibilityIdentifier("player.progress")
                    Text(time(Double(player?.snapshot.current?.duration ?? 0)))
                        .frame(width: 32, alignment: .leading)
                }
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(palette.muted)
            }
            .frame(width: min(600, max(0, (geometry.size.width - 48) / 2 - 48)))
            .offset(y: 4)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Button { player?.mute() } label: {
                        volumeIcon(volume: player?.snapshot.volume ?? 1, muted: player?.snapshot.muted == true, filled: false)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 24, height: 14, alignment: .leading)
                            .frame(height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.muted)
                    .help(Text(player?.snapshot.muted == true ? "player.unmute" : "player.mute"))
                    .accessibilityLabel(Text(player?.snapshot.muted == true ? "player.unmute" : "player.mute"))
                    .accessibilityIdentifier("player.mute")
                    AppSlider(value: Binding(
                        get: { player?.snapshot.muted == true ? 0 : (player?.snapshot.volume ?? 1) },
                        set: { player?.volume($0) }
                    ), allowsScrollWheel: true, label: "player.volume")
                    .accessibilityIdentifier("player.volume")
                }
                .frame(width: 112)
                .padding(.trailing, 8)
                ForEach([MainLayoutState.Drawer.lyrics, .queue]) { panel in
                    Button { toggle(panel) } label: {
                        Label(panel.title, systemImage: panel == .lyrics ? "quote.bubble" : "list.bullet")
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(selectedPanel == panel ? Color.accentColor : palette.muted)
                    .accessibilityAddTraits(selectedPanel == panel ? .isSelected : [])
                    .help(Text(panel.title))
                    .accessibilityIdentifier("layout.toggle.\(panel.rawValue)")
                }
                Button(action: showMiniPlayer) {
                    Image(systemName: "pip")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(palette.muted)
                .help(Text("player.mini_player"))
                .accessibilityLabel(Text("player.mini_player"))
                .accessibilityIdentifier("player.miniPlayer")
                Button(action: openFullscreen) {
                    Image(systemName: "arrow.down.left.and.arrow.up.right.rectangle")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(palette.muted)
                .help(Text("player.fullscreen"))
                .accessibilityLabel(Text("player.fullscreen"))
                .accessibilityIdentifier("player.fullscreen")
                .focused(fullscreenFocused)
            }
            .frame(maxWidth: .infinity)
            }
            .frame(height: geometry.size.height)
            .padding(.horizontal, 24)
        }
        .frame(height: 72)
        .background(palette.background)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.separator).frame(height: 1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layout.footer")
    }

    private func control(_ label: LocalizedStringKey, symbol: String, active: Bool = false, size: CGFloat, inactiveOpacity: Double = 0.5, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: 24, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? Color.accentColor : palette.text.opacity(inactiveOpacity))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func time(_ progress: Double) -> String {
        let seconds = max(0, Int(progress.rounded()))
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

private struct FooterFavoriteButton: View {
    @Environment(\.themePalette) private var palette
    let player: PlaybackModel?

    var body: some View {
        let track = player?.snapshot.current
        let favorite = track?.isFavorite == true
        let label: LocalizedStringKey = favorite ? "context_menu.remove_from_favorites" : "context_menu.add_to_favorites"
        Button { if let id = track?.id { player?.toggleFavorite(id) } } label: {
            Image(systemName: favorite ? "star.fill" : "star")
                .font(.system(size: 14))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text.opacity(favorite ? 0.7 : 0.4))
        .opacity(track == nil ? 0.3 : 1)
        .disabled(player?.canToggleFavorite != true)
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(favorite ? .isSelected : [])
        .accessibilityIdentifier("player.favorite")
    }
}

private struct FooterArtwork: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let image: NSImage?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.text.opacity(0.4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(palette.text.opacity(0.05))
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.text.opacity(0.15), lineWidth: 1))
            .compositingGroup()
            .scaleEffect(hovering && !reduceMotion ? 1.05 : 1)
            .shadow(color: .black.opacity(0.24), radius: 10, y: 5)
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.3), value: hovering)
        }
        .buttonStyle(StaticButtonStyle())
        .onHover { hovering = $0 }
        .help(Text("player.track_info"))
        .accessibilityLabel(Text("player.track_info"))
        .accessibilityIdentifier("layout.toggle.trackInfo")
    }
}

#Preview {
    ContentView(preferences: UserDefaults(suiteName: "Airmedy.LayoutPreview")!)
        .frame(width: 1280, height: 800)
        .modifier(AppAppearance(appearance: AppearanceState(preferences: UserDefaults(suiteName: "Airmedy.LayoutPreview")!)))
}
