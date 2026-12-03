import OSLog
import SwiftUI

struct LibraryCollectionPlaybackMenu: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    let trackIDs: [String]

    var body: some View {
        if let playback, !trackIDs.isEmpty {
            Button("player_play", systemImage: "play.fill") { playback.play(trackIDs) }
            Button("player_shuffle", systemImage: "shuffle") { playback.shuffle(trackIDs) }
            let queued = Set(playback.snapshot.queue.trackIDs)
            LibraryQueueActions(trackIDs: trackIDs, showAddToQueue: trackIDs.contains { !queued.contains($0) })
        }
    }
}

struct LibraryAlbumMenu: View {
    @Environment(SyncModel.self) private var syncModel: SyncModel?

    let album: LibraryAlbum
    @Binding var state: LibraryAlbumMenuState

    var body: some View {
        let trackIDs = album.tracks.map(\.id)
        LibraryCollectionPlaybackMenu(trackIDs: trackIDs)
        if let syncModel, !trackIDs.isEmpty {
            Section {
                Button("track_context_add_to_favorites", systemImage: "star") {
                    Task {
                        do {
                            try await syncModel.addTracksToPlaylist(trackIDs, playlistID: LibraryPlaylist.favoritesID)
                        } catch {
                            Log.sync.error("Unable to add album to Favorites: \(String(describing: error))")
                            state.addFailed = true
                        }
                    }
                }
                Button("track_context_add_to_playlist", systemImage: "text.badge.plus") {
                    state.playlistAlbum = album
                }
            }
        }
    }
}

struct LibraryAlbumMenuState {
    var playlistAlbum: LibraryAlbum?
    var addFailed = false
}

struct LibraryAlbumMenuPresentation: ViewModifier {
    @Binding var state: LibraryAlbumMenuState

    func body(content: Content) -> some View {
        content
            .sheet(item: $state.playlistAlbum) { album in
                LibraryAlbumPlaylistPicker(trackIDs: album.tracks.map(\.id))
            }
            .alert("library_album_add_error", isPresented: $state.addFailed) {
                Button("ok", role: .cancel) {}
            }
    }
}

private struct LibraryAlbumPlaylistPicker: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @State private var playlists: [LibraryPlaylist]?
    @State private var loadFailed = false
    @State private var addFailed = false
    @State private var isAdding = false

    let trackIDs: [String]

    var body: some View {
        NavigationStack {
            List(playlists ?? []) { playlist in
                Button {
                    guard let syncModel, !isAdding else { return }
                    isAdding = true
                    Task {
                        defer { isAdding = false }
                        do {
                            try await syncModel.addTracksToPlaylist(trackIDs, playlistID: playlist.id)
                            dismiss()
                        } catch {
                            Log.sync.error("Unable to add album to playlist: \(String(describing: error))")
                            addFailed = true
                        }
                    }
                } label: {
                    Label { playlist.title } icon: { Image(systemName: "music.note.list") }
                        .foregroundStyle(colors.textMain)
                }
            }
            .disabled(isAdding)
            .overlay {
                if loadFailed {
                    ContentUnavailableView("library_playlists_load_error", systemImage: "exclamationmark.triangle")
                } else if let playlists, playlists.isEmpty {
                    ContentUnavailableView("library_no_editable_playlists", systemImage: "music.note.list")
                } else if playlists == nil || isAdding {
                    ProgressView()
                }
            }
            .scrollContentBackground(.hidden)
            .background(colors.background)
            .navigationTitle(Text("track_context_add_to_playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel") { dismiss() }.disabled(isAdding)
                }
            }
        }
        .interactiveDismissDisabled(isAdding)
        .tint(colors.textMain)
        .alert("library_album_add_error", isPresented: $addFailed) {
            Button("ok", role: .cancel) {}
        }
        .task(id: [syncModel?.libraryRevision, syncModel?.playlistRevision]) {
            loadFailed = false
            do {
                let loaded = try await syncModel?.libraryPlaylists() ?? []
                try Task.checkCancellation()
                playlists = loaded.filter { !$0.isFavorites && !$0.isSmart && !$0.syncFailed }
            } catch {
                guard !Task.isCancelled else { return }
                playlists = nil
                loadFailed = true
                Log.sync.error("Unable to load album playlist choices: \(String(describing: error))")
            }
        }
    }
}
