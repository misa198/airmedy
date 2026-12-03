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
    var showsQueueActions = true
    var removablePlaylistID: String?
    var lyricsDuration: Double?
    var onNavigate: ((LibraryTrackDestination) -> Void)?
    @Binding var menu: LibraryTrackMenuState

    var body: some View {
        Section {
            if showsQueueActions {
                let actions = Self.queueActions(for: track.id, in: playback?.snapshot.queue, isQueueRow: false)
                if actions.playNext {
                    LibraryQueueActions(trackIDs: [track.id], showAddToQueue: actions.add)
                }
            }
            Button("track_context_track_info", systemImage: "info.circle") { menu.sheet = .info(track.id) }
            if lyrics != nil {
                Button("track_context_find_lyrics", systemImage: "magnifyingglass") {
                    menu.sheet = .lyrics(FindLyricsTrack(id: track.id, title: track.title, artist: track.lyricsArtist,
                                                         durationSeconds: lyricsDuration ?? Double(track.duration)))
                }
            }
        }
        if let syncModel {
            Section {
                let isFavorite = favoriteTrackIDs.contains(track.id)
                Button(isFavorite ? "track_context_remove_from_favorites" : "track_context_add_to_favorites",
                       systemImage: isFavorite ? "star.slash" : "star") {
                    LibraryTrackMenuState.updateMembership(syncModel, trackID: track.id,
                                                           playlistID: LibraryPlaylist.favoritesID,
                                                           isMember: !isFavorite, menu: $menu)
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
                        navigate(.album(albumID), with: router)
                    }
                }
                if let artist = track.links.artists.first, track.links.artists.count == 1 {
                    Button("track_context_go_to_artist", systemImage: "person") {
                        navigate(.artist(artist), with: router)
                    }
                } else if !track.links.artists.isEmpty {
                    Menu("track_context_go_to_artists", systemImage: "person.2") {
                        ForEach(track.links.artists) { artist in
                            Button(artist.name) {
                                navigate(.artist(artist), with: router)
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
                    LibraryTrackMenuState.updateMembership(syncModel, trackID: track.id, playlistID: removablePlaylistID,
                                                           isMember: false, menu: $menu)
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

    static func queueActions(for trackID: String, in queue: PlaybackSnapshot.Queue?, isQueueRow: Bool)
        -> (playNext: Bool, add: Bool, remove: Bool) {
        guard let queue, queue.currentTrackID != trackID else { return (false, false, false) }
        let isQueued = queue.trackIDs.contains(trackID)
        return (isQueued || !isQueueRow, !isQueueRow && !isQueued, isQueueRow && isQueued)
    }

    private func navigate(_ destination: LibraryTrackDestination, with router: AppRouter) {
        if let onNavigate {
            onNavigate(destination)
        } else {
            router.push(destination, in: .library)
        }
    }
}

struct LibraryTrackMenuState {
    var sheet: LibraryTrackSheet?
    var membershipFailed = false

    @MainActor
    static func updateMembership(_ syncModel: SyncModel, trackID: String, playlistID: String, isMember: Bool,
                                 menu: Binding<Self>, onSuccess: @escaping () -> Void = {}) {
        Task {
            do {
                if isMember, playlistID == LibraryPlaylist.favoritesID {
                    try await addToFavorites([trackID], using: syncModel)
                } else {
                    try await syncModel.updateTrackMembership(trackID, playlistID: playlistID, isMember: isMember)
                }
                onSuccess()
            } catch {
                Log.sync.error("Unable to update track membership: \(String(describing: error))")
                menu.wrappedValue.membershipFailed = true
            }
        }
    }
}

@MainActor
func addToFavorites(_ trackIDs: [String], using syncModel: SyncModel) async throws {
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    try await syncModel.addTracksToPlaylist(trackIDs, playlistID: LibraryPlaylist.favoritesID)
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
