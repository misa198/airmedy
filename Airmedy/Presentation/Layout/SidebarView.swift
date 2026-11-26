import SwiftUI
import AppKit

enum SidebarDestination: Hashable {
    case search, home, recentlyAdded, artists, albums, tracks, genres, composers
    case artist(String, String)
    case genre(String, String)
    case composer(String, String)
    case album(String, String)
    case allPlaylists, playlist(String), settings

    static let library: [Self] = [.home, .recentlyAdded, .artists, .albums, .tracks, .genres, .composers]
    var sidebarSelection: Self {
        switch self {
        case .album: .albums
        case .artist: .artists
        case .genre: .genres
        case .composer: .composers
        default: self
        }
    }

    var key: String {
        switch self {
        case .search: "sidebar.search"
        case .home: "sidebar.home"
        case .recentlyAdded: "sidebar.recently_added"
        case .artists: "sidebar.artists"
        case .artist(let id, _): "artist.\(id)"
        case .genre(let id, _): "genre.\(id)"
        case .composer(let id, _): "composer.\(id)"
        case .album(let id, _): "album.\(id)"
        case .albums: "sidebar.albums"
        case .tracks: "sidebar.tracks"
        case .genres: "sidebar.genres"
        case .composers: "sidebar.composers"
        case .allPlaylists: "sidebar.all_playlists"
        case .playlist(let id): "sidebar.playlist.\(id)"
        case .settings: "sidebar.settings"
        }
    }

    var title: Text {
        if case .playlist = self { Text("library.playlist") }
        else if let entity = selectedEntity { Text(verbatim: entity.name) }
        else if case .album(_, let name) = self { Text(verbatim: name) }
        else { Text(LocalizedStringKey(key)) }
    }

    var selectedEntity: (id: String, name: String)? {
        switch self {
        case .artist(let id, let name), .genre(let id, let name), .composer(let id, let name): (id, name)
        default: nil
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .home: "house"
        case .recentlyAdded: "clock"
        case .artists: "person.2"
        case .artist: "person"
        case .album: "opticaldisc"
        case .albums: "opticaldisc"
        case .tracks: "music.note"
        case .playlist: "music.note.list"
        case .genres, .genre: "guitars"
        case .composers, .composer: "pencil.and.outline"
        case .allPlaylists: "square.grid.2x2"
        case .settings: "gearshape"
        }
    }
}

struct SidebarView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: SidebarDestination
    @State private var isFullScreen = false
    @GestureState private var playlistGestureActive = false
    @State private var playlistDrag: VerticalReorderDrag?
    @AppStorage("playlists.sidebarOrder") private var playlistOrder = Data()
    let shuffleLibrary: () -> Void
    let pinnedPlaylists: [Playlist]
    let createPlaylist: (() -> Void)?
    let playlistActions: (Playlist) -> [LiquidGlassContextMenu.Item]

    private let rowHeight: CGFloat = 36
    private let playlistSpacing: CGFloat = 2

    private var orderedPlaylists: [Playlist] {
        PinnedPlaylistOrder.apply(playlistOrder, to: pinnedPlaylists)
    }

    private var reorderAnimation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.18) }

    var body: some View {
        let ordered = orderedPlaylists
        let ids = ordered.map(\.id)
        let drag = playlistDrag?.ids == ids ? playlistDrag : nil
        VStack(spacing: 0) {
            row(.search)
                .padding(.vertical, 8)
            separator

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(SidebarDestination.library, id: \.self) { destination in
                        if destination == .tracks {
                            row(destination)
                                .simultaneousGesture(TapGesture(count: 2).onEnded { playShuffledLibrary() })
                                .accessibilityAction(named: Text("player.shuffle"), playShuffledLibrary)
                        } else {
                            row(destination)
                        }
                    }
                }
                .padding(.vertical, 8)

                separator

                LazyVStack(spacing: playlistSpacing, pinnedViews: [.sectionHeaders]) {
                    Section {
                        row(.allPlaylists)
                        ForEach(Array(ordered.enumerated()), id: \.element.id) { index, playlist in
                            playlistRow(playlist, index: index, ids: ids, drag: drag)
                        }
                    } header: {
                        HStack(spacing: 8) {
                            Image(systemName: "book.closed")
                            Text("sidebar.playlists")
                                .textCase(.uppercase)
                                .tracking(1.5)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if let createPlaylist {
                                Button(action: createPlaylist) {
                                    Label("sidebar.new_playlist", systemImage: "plus")
                                        .frame(width: 28, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .help(Text("sidebar.new_playlist"))
                                .accessibilityIdentifier("sidebar.new_playlist")
                            }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.muted)
                        .padding(.leading, 24)
                        .padding(.trailing, 16)
                        .padding(.vertical, 4)
                        .background(palette.background)
                        .zIndex(2)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)

            separator
            row(.settings)
                .padding(.vertical, 12)
        }
        .padding(.top, isFullScreen ? 0 : 24)
        .background(palette.background)
        .background(FullScreenObserver(isFullScreen: $isFullScreen))
        .accessibilityElement(children: .contain)
        .onChange(of: playlistGestureActive) { _, active in
            if !active { withAnimation(reorderAnimation) { playlistDrag = nil } }
        }
    }

    private var separator: some View {
        Rectangle().fill(palette.separator).frame(height: 1).padding(.horizontal, 12)
    }

    private func playShuffledLibrary() {
        selection = .tracks
        shuffleLibrary()
    }

    private func playlistRow(_ playlist: Playlist, index: Int, ids: [String], drag: VerticalReorderDrag?) -> some View {
        let id = playlist.id
        let lifted = drag?.source == index
        let neighborOffset = drag?.neighborOffset(at: index) ?? 0
        return row(.playlist(id), title: Text(verbatim: playlist.displayName(locale: locale)),
                   symbol: playlist.symbol, lifted: lifted)
            .offset(y: neighborOffset)
            .animation(reorderAnimation, value: neighborOffset)
            .offset(y: lifted ? drag?.offset ?? 0 : 0)
            .zIndex(lifted ? 1 : 0)
            .highPriorityGesture(playlistReorderGesture(at: index, ids: ids), isEnabled: ids.count > 1)
            .modifier(LiquidGlassContextMenu(items: playlistActions(playlist)))
            .accessibilityActions {
                if index > 0 { Button("sidebar.move_playlist_up") { movePlaylist(id, to: ids[index - 1]) } }
                if index + 1 < ids.count { Button("sidebar.move_playlist_down") { movePlaylist(id, to: ids[index + 1]) } }
            }
    }

    private func playlistReorderGesture(at index: Int, ids: [String]) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($playlistGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                if var drag = playlistDrag {
                    guard drag.ids == ids, drag.source == index else { return }
                    drag.translation = value.translation.height
                    playlistDrag = drag
                } else if abs(value.translation.height) >= 4 {
                    playlistDrag = VerticalReorderDrag(ids: ids, source: index, stride: rowHeight + playlistSpacing,
                                                      translation: value.translation.height)
                }
            }
            .onEnded { value in
                withAnimation(reorderAnimation) {
                    if var drag = playlistDrag, drag.ids == orderedPlaylists.map(\.id) {
                        drag.translation = value.translation.height
                        movePlaylist(drag.ids[drag.source], to: drag.ids[drag.destination])
                    }
                    playlistDrag = nil
                }
            }
    }

    private func movePlaylist(_ source: String, to target: String) {
        if let order = PinnedPlaylistOrder.moving(source, to: target, in: orderedPlaylists) { playlistOrder = order }
    }

    private func row(_ destination: SidebarDestination, title: Text? = nil, symbol: String? = nil,
                     lifted: Bool = false) -> some View {
        let isSelected = selection.sidebarSelection == destination
        let title = title ?? destination.title
        return Button {
            selection = destination
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol ?? destination.symbol)
                    .frame(width: 16)
                title
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 14))
            .foregroundStyle(isSelected ? Color.accentColor : palette.muted)
            .padding(.horizontal, 12)
            .frame(height: rowHeight)
            .background(isSelected ? palette.separator : .clear, in: RoundedRectangle(cornerRadius: 10))
            .background(lifted ? palette.surface : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(StaticButtonStyle())
        .padding(.horizontal, 12)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(destination.key)
        .help(title)
    }
}

enum PinnedPlaylistOrder {
    static func apply(_ order: Data, to playlists: [Playlist]) -> [Playlist] {
        guard let ids = try? JSONDecoder().decode([String].self, from: order) else { return playlists }
        var remaining = Dictionary(uniqueKeysWithValues: playlists.map { ($0.id, $0) })
        let ordered = ids.compactMap { remaining.removeValue(forKey: $0) }
        return ordered + playlists.filter { remaining[$0.id] != nil }
    }

    static func moving(_ source: String, to target: String, in playlists: [Playlist]) -> Data? {
        var ids = playlists.map(\.id)
        guard source != target, let from = ids.firstIndex(of: source), let to = ids.firstIndex(of: target) else {
            return nil
        }
        ids.remove(at: from)
        ids.insert(source, at: to)
        return try? JSONEncoder().encode(ids)
    }
}

struct FullScreenObserver: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.update = { isFullScreen = $0 }
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {
        view.update = { isFullScreen = $0 }
    }

    final class WindowView: NSView {
        var update: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: window)
            }
            refresh()
        }

        @objc private func refresh() {
            update?(window?.styleMask.contains(.fullScreen) == true)
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

struct NavigationPlaceholder: View {
    @Environment(\.themePalette) private var palette
    let destination: SidebarDestination

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: destination.symbol)
                .font(.system(size: 36, weight: .light))
                .accessibilityHidden(true)
            destination.title
                .font(.title2)
                .accessibilityIdentifier("navigation.title")
            Text("layout.placeholder")
                .font(.callout)
        }
        .foregroundStyle(palette.muted)
        .padding(.top, 40)
        .padding(24)
        .accessibilityElement(children: .contain)
    }
}
