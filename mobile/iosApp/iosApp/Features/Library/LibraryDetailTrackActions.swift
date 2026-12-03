import OSLog
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var libraryFavoriteTrackIDs: Set<String> = []
}

struct LibraryDetailTrackActions: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(PlayerLyricsModel.self) private var lyrics: PlayerLyricsModel?

    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(\.libraryFavoriteTrackIDs) private var favoriteTrackIDs

    let track: LibraryDetailTrack
    var showsAlbum = true
    var removablePlaylistID: String?
    @Binding var menu: LibraryTrackMenuState

    var body: some View {
        Section {
            if let queue = playback?.snapshot.queue, queue.currentTrackID != track.id {
                LibraryQueueActions(trackIDs: [track.id], showAddToQueue: !queue.trackIDs.contains(track.id))
            }
            Button("track_context_track_info", systemImage: "info.circle") { menu.sheet = .info(track.id) }
            if lyrics != nil {
                Button("track_context_find_lyrics", systemImage: "magnifyingglass") {
                    menu.sheet = .lyrics(FindLyricsTrack(id: track.id, title: track.title, artist: track.lyricsArtist,
                                                         durationSeconds: Double(track.duration)))
                }
            }
        }
        if let syncModel {
            Section {
                let isFavorite = favoriteTrackIDs.contains(track.id)
                Button(isFavorite ? "track_context_remove_from_favorites" : "track_context_add_to_favorites",
                       systemImage: isFavorite ? "star.slash" : "star") {
                    updateMembership(syncModel, playlistID: LibraryPlaylist.favoritesID, isMember: !isFavorite)
                }
                Button("track_context_add_to_playlist", systemImage: "text.badge.plus") {
                    menu.sheet = .playlist(track.id)
                }
            }
        }
        if let router {
            Section {
                if showsAlbum, let albumID = track.links.albumID {
                    Button("track_context_go_to_album", systemImage: "opticaldisc") {
                        router.push(LibraryTrackDestination.album(albumID), in: .library)
                    }
                }
                if let artist = track.links.artists.first, track.links.artists.count == 1 {
                    Button("track_context_go_to_artist", systemImage: "person") {
                        router.push(LibraryTrackDestination.artist(artist), in: .library)
                    }
                } else if !track.links.artists.isEmpty {
                    Menu("track_context_go_to_artists", systemImage: "person.2") {
                        ForEach(track.links.artists) { artist in
                            Button(artist.name) {
                                router.push(LibraryTrackDestination.artist(artist), in: .library)
                            }
                        }
                    }
                    .menuOrder(.fixed)
                }
            }
        }
        if let syncModel, let removablePlaylistID {
            Section {
                Button(role: .destructive) {
                    updateMembership(syncModel, playlistID: removablePlaylistID, isMember: false)
                } label: {
                    Label {
                        Text("track_context_remove_from_playlist")
                    } icon: {
                        if let trash = UIImage(systemName: "trash") {
                            Image(uiImage: trash.withTintColor(.systemRed, renderingMode: .alwaysOriginal))
                                .renderingMode(.original)
                        }
                    }
                }
            }
        }
    }

    private func updateMembership(_ syncModel: SyncModel, playlistID: String, isMember: Bool) {
        Task {
            do {
                try await syncModel.updateTrackMembership(track.id, playlistID: playlistID, isMember: isMember)
            } catch {
                Log.sync.error("Unable to update track membership: \(String(describing: error))")
                menu.membershipFailed = true
            }
        }
    }
}

struct LibraryTrackMenuState {
    var sheet: LibraryTrackSheet?
    var membershipFailed = false
}

struct LibraryTrackMenuPresentation: ViewModifier {
    @Binding var menu: LibraryTrackMenuState

    func body(content: Content) -> some View {
        content
            .sheet(item: $menu.sheet) { LibraryTrackSheetContent(sheet: $0) }
            .alert("library_track_membership_error", isPresented: $menu.membershipFailed) {
                Button("ok", role: .cancel) {}
            }
    }
}

enum LibraryTrackSheet: Identifiable {
    case info(String)
    case playlist(String)
    case lyrics(FindLyricsTrack)

    var id: String {
        switch self {
        case .info(let id): "info-\(id)"
        case .playlist(let id): "playlist-\(id)"
        case .lyrics(let track): "lyrics-\(track.id)"
        }
    }
}

struct LibraryTrackSheetContent: View {
    @Environment(PlayerLyricsModel.self) private var lyrics: PlayerLyricsModel?

    let sheet: LibraryTrackSheet

    var body: some View {
        switch sheet {
        case .info(let id):
            LibraryTrackInfoView(trackID: id)
        case .playlist(let id):
            LibraryPlaylistPicker(trackIDs: [id], membershipTrackID: id)
        case .lyrics(let track):
            if let lyrics {
                FindLyricsView(track: track, lyrics: lyrics)
            }
        }
    }
}
