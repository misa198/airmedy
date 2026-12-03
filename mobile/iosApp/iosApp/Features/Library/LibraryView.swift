import OSLog
import SwiftUI
import UIKit

struct LibraryView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @State private var favoriteTrackIDs: Set<String> = []
    @State private var trackMenu = LibraryTrackMenuState()
    @State private var recentTracks: [LibraryDetailTrack] = []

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
                RecentlyAddedGrid(tracks: recentTracks, menu: $trackMenu)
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
        .navigationDestination(for: LibraryTrackDestination.self) { route in
            switch route {
            case .album(let id): LibraryLinkedAlbumView(albumID: id)
            case .artist(let artist): LibraryTracksView(artist: artist)
            }
        }
        .modifier(LibraryTrackMenuPresentation(menu: $trackMenu))
        .environment(\.libraryFavoriteTrackIDs, favoriteTrackIDs)
        .task(id: [syncModel?.libraryRevision, syncModel?.playlistRevision]) {
            do {
                let ids = try await syncModel?.favoriteTrackIDs() ?? []
                try Task.checkCancellation()
                favoriteTrackIDs = ids
            } catch {
                guard !Task.isCancelled else { return }
                Log.sync.error("Unable to load Favorites: \(String(describing: error))")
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
    let tracks: [LibraryDetailTrack]
    @Binding var menu: LibraryTrackMenuState
    @Environment(\.airmedyColors) private var colors
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @State private var menuFeedback = UIImpactFeedbackGenerator(style: .medium)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("library_recently_added")
                .font(.title2.weight(.semibold))
                .foregroundStyle(colors.textMain)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    Menu {
                        LibraryDetailTrackActions(track: track, menu: $menu)
                    } label: {
                        DiscCard(title: track.title, subtitle: track.artists, artworkURL: track.artworkURL)
                            .contentShape(.rect)
                    } primaryAction: {
                        playback?.play(tracks.map(\.id), startIndex: index)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .menuOrder(.fixed)
                    .tint(Color(uiColor: .label))
                    .simultaneousGesture(LongPressGesture().onEnded { _ in
                        menuFeedback.impactOccurred()
                    })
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
            LibraryDetailTrack(id: "1", title: "First track", artists: "An artist", artworkURL: nil),
            LibraryDetailTrack(id: "2", title: "Another newly added track", artists: "Another artist", artworkURL: nil)
        ], menu: .constant(LibraryTrackMenuState()))
        .padding(20)
    }
    .airmedyTheme(.system)
}

private struct LibraryLinkedAlbumView: View {
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @State private var album: LibraryAlbum?
    @State private var isLoading = true

    let albumID: String

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else {
                LibraryAlbumDetailView(album: album)
            }
        }
        .task(id: syncModel?.libraryRevision) {
            do {
                let albums = try await syncModel?.libraryAlbums(albumID: albumID) ?? []
                try Task.checkCancellation()
                album = albums.first
            } catch {
                guard !Task.isCancelled else { return }
                album = nil
                Log.sync.error("Unable to load linked album: \(String(describing: error))")
            }
            isLoading = false
        }
    }
}
