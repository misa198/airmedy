import OSLog
import SwiftUI

struct LibraryView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @State private var recentTracks: [RecentlyAddedTrack] = []

    var body: some View {
        List {
            ForEach(LibraryRoute.allCases) { route in
                NavigationLink(value: route) {
                    Label {
                        Text(route.title)
                    } icon: {
                        Image(systemName: route.symbol)
                            .foregroundStyle(colors.primary)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(route == LibraryRoute.allCases.first ? .hidden : .automatic, edges: .top)
                .listRowSeparator(route == .playlists ? .visible : .automatic, edges: .bottom)
                .accessibilityIdentifier("library.\(route.rawValue)")
            }

            if !recentTracks.isEmpty {
                RecentlyAddedGrid(tracks: recentTracks)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden, edges: .bottom)
                    .listRowInsets(EdgeInsets(top: 20, leading: 20, bottom: 16, trailing: 20))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background)
        // Keep the system bar visible across the stack so it can animate its items in place.
        .navigationTitle(Text(AppTab.library.title))
        .toolbarTitleDisplayMode(.inlineLarge)
        .navigationDestination(for: LibraryRoute.self) { route in
            switch route {
            case .tracks: LibraryTracksView()
            case .albums: LibraryAlbumsView()
            case .playlists: LibraryPlaylistsView()
            default: LibraryPlaceholderView(route: route)
            }
        }
        .accessibilityIdentifier("screen.library")
        .task(id: syncModel?.libraryRevision) {
            guard let syncModel else { return }
            do {
                let tracks = try await syncModel.recentlyAddedTracks()
                guard !Task.isCancelled else { return }
                recentTracks = tracks
            } catch {
                Log.sync.error("Unable to load recently added tracks: \(String(describing: error))")
            }
        }
    }
}

private struct RecentlyAddedGrid: View {
    let tracks: [RecentlyAddedTrack]
    @Environment(\.airmedyColors) private var colors
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("library_recently_added")
                .font(.title2.weight(.semibold))
                .foregroundStyle(colors.textMain)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        playback?.play(tracks.map(\.id), startIndex: index)
                    } label: {
                        DiscCard(title: track.title, subtitle: track.artists, artworkURL: track.artworkURL)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("library.recentlyAdded.\(track.id)")
                }
            }
        }
        .accessibilityIdentifier("library.recentlyAdded")
    }
}

private enum LibraryRoute: String, CaseIterable, Identifiable {
    case search
    case artists
    case albums
    case tracks
    case genres
    case composers
    case playlists

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .search: "library_search"
        case .artists: "library_artists"
        case .albums: "library_albums"
        case .tracks: "library_tracks"
        case .genres: "library_genres"
        case .composers: "library_composers"
        case .playlists: "library_playlists"
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .artists: "person.2"
        case .albums: "opticaldisc"
        case .tracks: "music.note"
        case .genres: "guitars"
        case .composers: "pencil.and.outline"
        case .playlists: "music.note.list"
        }
    }
}

private struct LibraryPlaceholderView: View {
    let route: LibraryRoute
    @Environment(\.airmedyColors) private var colors

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("placeholder_library")
            } icon: {
                Image(systemName: route.symbol)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background)
        .navigationTitle(Text(route.title))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.library.\(route.rawValue)")
    }
}

#Preview {
    NavigationStack {
        LibraryView()
    }
    .airmedyTheme(.system)
}

#Preview("Recently Added") {
    ScrollView {
        RecentlyAddedGrid(tracks: [
            RecentlyAddedTrack(id: "1", title: "First track", artists: "An artist", artworkURL: nil),
            RecentlyAddedTrack(id: "2", title: "Another newly added track", artists: "Another artist", artworkURL: nil)
        ])
        .padding(20)
    }
    .airmedyTheme(.system)
}
