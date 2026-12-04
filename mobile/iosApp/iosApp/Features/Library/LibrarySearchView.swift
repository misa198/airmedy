import OSLog
import SwiftUI

struct LibrarySearchView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.locale) private var locale
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @FocusState private var searchFocused: Bool
    @ScaledMetric(relativeTo: .body) private var trackRowHeight = 56.0
    @State private var query = ""
    @State private var source: (revision: [Int?], items: LibrarySearchResults)?
    @State private var response: (request: Request, results: LibrarySearchResults?)?
    @State private var selection: Destination?
    @State private var trackMenu = LibraryTrackMenuState()
    @State private var albumMenu = LibraryAlbumMenuState()

    var body: some View {
        let request = Request(query: query.trimmingCharacters(in: .whitespacesAndNewlines), revision: revision,
                              favoritesName: String(localized: "library_favorites", locale: locale))
        VStack(spacing: 0) {
            LibrarySearchField(query: $query, focused: $searchFocused, prompt: "library_search_placeholder")
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .accessibilityIdentifier("library.search.query")

            ScrollView {
                if request.query.isEmpty {
                    status("library_search_placeholder", description: "library_search_empty_description")
                } else if let response, response.request == request {
                    if let results = response.results {
                        if results.isEmpty {
                            status("library_search_no_results_title", description: "library_search_no_results_description")
                        } else {
                            sections(results)
                        }
                    } else {
                        ContentUnavailableView("library_search_load_error", systemImage: "exclamationmark.triangle")
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(24)
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(colors.background)
        .navigationTitle(Text("library_search"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selection, destination: destination)
        .modifier(LibraryTrackMenuPresentation(menu: $trackMenu))
        .modifier(LibraryAlbumMenuPresentation(state: $albumMenu))
        .accessibilityIdentifier("screen.library.search")
        .task(id: request) { await search(request) }
    }

    private var revision: [Int?] { [syncModel?.libraryRevision, syncModel?.playlistRevision] }

    private func status(_ title: LocalizedStringResource, description: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(colors.textMuted)
                .accessibilityHidden(true)
                .padding(.bottom, 4)
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(colors.textMain)
                .accessibilityAddTraits(.isHeader)
            Text(description)
                .font(.subheadline)
                .foregroundStyle(colors.textMuted)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.card, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func sections(_ results: LibrarySearchResults) -> some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            if !results.tracks.isEmpty {
                section("library_tracks") { trackGrid(results.tracks) }
            }
            cards("library_albums", results.albums) { album in
                LibraryAlbumItem(album: album, grid: true, menu: $albumMenu) { open(.album(album.id)) }
            }
            entityCards(.artists, results.artists)
            cards("library_playlists", results.playlists) { playlist in
                Button { open(.playlist(playlist.id)) } label: {
                    DiscCard(title: playlist.isFavorites ? String(localized: "library_favorites", locale: locale) : playlist.name,
                             subtitle: "", artworkURL: playlist.customArtworkURL ?? playlist.tracks.first?.artworkURL,
                             placeholderSymbol: "music.note.list")
                }
                .buttonStyle(.plain)
            }
            entityCards(.composers, results.composers)
        }
        .padding(.vertical, 12)
    }

    private func trackGrid(_ tracks: [LibraryTrack]) -> some View {
        let ids = tracks.map(\.id)
        let height = max(56, trackRowHeight)
        return LazyHGrid(rows: Array(repeating: GridItem(.fixed(height), spacing: 0), count: 3), spacing: 12) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                LibraryTrackMenuRow(track: track.detailTrack, menu: $trackMenu) {
                    searchFocused = false
                    playback?.play(ids, startIndex: index)
                } rowLabel: {
                    LibraryArtworkRowLabel(title: track.title, subtitle: track.artists, artworkURL: track.artworkURL)
                }
                .frame(height: height)
                .containerRelativeFrame(.horizontal) { length, _ in max(0, min(320, length - 12)) }
                .overlay(alignment: .bottom) {
                    if index < tracks.count - 1 && index % 3 != 2 { Divider().padding(.horizontal, 12) }
                }
                .accessibilityIdentifier("library.search.track.\(track.id)")
            }
        }
        .frame(height: height * 3)
    }

    private func entityCards(_ kind: LibraryEntityKind, _ entities: [LibraryEntity]) -> some View {
        cards(kind.title, entities) { entity in
            Button { open(.entity(kind, entity.id)) } label: {
                DiscCard(title: entity.name, subtitle: "", artworkURL: entity.artworkURL,
                         placeholderSymbol: kind.symbol, isCircular: true)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func cards<Item: Identifiable, Card: View>(_ title: LocalizedStringResource, _ items: [Item],
                                                       @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        if !items.isEmpty {
            section(title) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in card(item).frame(width: 160, alignment: .topLeading) }
                }
            }
        }
    }

    private func section<Content: View>(_ title: LocalizedStringResource,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundStyle(colors.textMuted)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 24)
            ScrollView(.horizontal, showsIndicators: false, content: content)
                .contentMargins(.horizontal, 24, for: .scrollContent)
        }
    }

    private func open(_ destination: Destination) {
        searchFocused = false
        selection = destination
    }

    @ViewBuilder
    private func destination(_ destination: Destination) -> some View {
        switch destination {
        case .album(let id): LibraryLinkedAlbumView(albumID: id)
        case .entity(let kind, let id): LibraryEntityDetailView(kind: kind, entityID: id)
        case .playlist(let id): LibrarySearchPlaylistDetail(id: id)
        }
    }

    private func search(_ request: Request) async {
        if source?.revision != request.revision { source = nil }
        guard !request.query.isEmpty else {
            response = nil
            return
        }
        guard response?.request != request || response?.results == nil else { return }
        do {
            try await Task.sleep(for: .milliseconds(200))
            let items: LibrarySearchResults
            if let source {
                items = source.items
            } else {
                async let tracks = syncModel?.libraryTracks(includeSearchMetadata: true) ?? []
                async let albums = syncModel?.libraryAlbums() ?? []
                async let artists = syncModel?.libraryEntities(.artists) ?? []
                async let playlists = syncModel?.libraryPlaylists() ?? []
                async let composers = syncModel?.libraryEntities(.composers) ?? []
                items = try await LibrarySearchResults(tracks: tracks, albums: albums, artists: artists,
                                                       playlists: playlists, composers: composers)
                try Task.checkCancellation()
                guard request.revision == revision else { return }
                source = (request.revision, items)
            }
            let results = try await items.matching(request.query, favoritesName: request.favoritesName)
            try Task.checkCancellation()
            guard request.revision == revision else { return }
            response = (request, results)
        } catch {
            guard !Task.isCancelled, request.revision == revision else { return }
            response = (request, nil)
            Log.sync.error("Unable to search the library: \(String(describing: error))")
        }
    }

    private struct Request: Equatable {
        let query: String
        let revision: [Int?]
        let favoritesName: String
    }

    private enum Destination: Hashable {
        case album(String)
        case entity(LibraryEntityKind, String)
        case playlist(String)
    }
}

private struct LibrarySearchPlaylistDetail: View {
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @State private var playlist: LibraryPlaylist?
    @State private var isLoading = true
    let id: String

    var body: some View {
        LibraryPlaylistDetailView(playlist: playlist, isLoading: isLoading)
            .task(id: [syncModel?.libraryRevision, syncModel?.playlistRevision]) {
                do {
                    let playlists = try await syncModel?.libraryPlaylists() ?? []
                    try Task.checkCancellation()
                    playlist = playlists.first { $0.id == id }
                } catch {
                    guard !Task.isCancelled else { return }
                    Log.sync.error("Unable to load playlist: \(String(describing: error))")
                }
                isLoading = false
            }
    }
}

#Preview {
    NavigationStack { LibrarySearchView() }
        .airmedyTheme(.system)
}
