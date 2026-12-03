import OSLog
import SwiftUI

struct LibraryAlbumMenu<Content: View>: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(\.locale) private var locale

    let album: LibraryAlbum
    @Binding var state: LibraryAlbumMenuState
    @ViewBuilder let content: (@escaping () -> [LibraryMenuItem]) -> Content

    var body: some View {
        content { items }
    }

    private var items: [LibraryMenuItem] {
        let trackIDs = album.tracks.map(\.id)
        guard !trackIDs.isEmpty else { return [] }
        var items: [LibraryMenuItem] = []
        if let playback {
            let queued = Set(playback.snapshot.queue.trackIDs)
            items = [
                .action("player_play", "play.fill", locale: locale) { playback.play(trackIDs) },
                .action("player_shuffle", "shuffle", locale: locale) { playback.shuffle(trackIDs) }
            ]
            items += LibraryQueueActions.items(playback: playback, trackIDs: trackIDs,
                                               showAddToQueue: trackIDs.contains { !queued.contains($0) }, locale: locale)
        }
        if let syncModel {
            items.append(.section([
                .action("track_context_add_to_favorites", "star", locale: locale) {
                    Task {
                        do {
                            try await addToFavorites(trackIDs, using: syncModel)
                        } catch {
                            Log.sync.error("Unable to add album to Favorites: \(String(describing: error))")
                            state.addFailed = true
                        }
                    }
                },
                .action("track_context_add_to_playlist", "text.badge.plus", locale: locale) {
                    state.playlistAlbum = album
                }
            ]))
        }
        return items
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
                LibraryPlaylistPicker(trackIDs: album.tracks.map(\.id))
            }
            .alert("library_album_add_error", isPresented: $state.addFailed) {
                Button("ok", role: .cancel) {}
            }
    }
}

struct LibraryPlaylistPicker: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @State private var playlists: [LibraryPlaylist]?
    @State private var loadFailed = false
    @State private var addFailed = false
    @State private var isAdding = false
    @State private var showCreate = false

    let trackIDs: [String]
    var membershipTrackID: String?

    var body: some View {
        NavigationStack {
            List {
                if membershipTrackID != nil {
                    Button("playlist_create", systemImage: "plus") { showCreate = true }
                        .foregroundStyle(colors.textMain)
                }
                ForEach(playlists ?? []) { playlist in
                    let containsTrack = membershipTrackID.map { playlist.trackIDs.contains($0) } ?? false
                    Button {
                        Task { await changeMembership(in: playlist.id, isMember: !containsTrack) }
                    } label: {
                        Label {
                            playlist.title
                        } icon: {
                            Image(systemName: containsTrack ? "checkmark" : "music.note.list")
                        }
                        .foregroundStyle(colors.textMain)
                    }
                    .accessibilityAddTraits(containsTrack ? .isSelected : [])
                }
                if membershipTrackID != nil, playlists?.isEmpty == true {
                    Text("library_no_editable_playlists").foregroundStyle(colors.textMuted)
                }
            }
            .disabled(isAdding)
            .overlay {
                if loadFailed {
                    ContentUnavailableView("library_playlists_load_error", systemImage: "exclamationmark.triangle")
                } else if membershipTrackID == nil, playlists?.isEmpty == true {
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
        .sheet(isPresented: $showCreate) {
            LibraryPlaylistEditor { id in
                await changeMembership(in: id, isMember: true)
            }
        }
        .interactiveDismissDisabled(isAdding)
        .tint(colors.textMain)
        .alert(membershipTrackID == nil ? "library_album_add_error" : "library_track_membership_error",
               isPresented: $addFailed) {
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
                Log.sync.error("Unable to load playlist choices: \(String(describing: error))")
            }
        }
    }

    private func changeMembership(in playlistID: String, isMember: Bool) async {
        guard let syncModel, !isAdding else { return }
        isAdding = true
        defer { isAdding = false }
        do {
            if let membershipTrackID {
                try await syncModel.updateTrackMembership(membershipTrackID, playlistID: playlistID, isMember: isMember)
            } else {
                try await syncModel.addTracksToPlaylist(trackIDs, playlistID: playlistID)
            }
            dismiss()
        } catch {
            Log.sync.error("Unable to update playlist membership: \(String(describing: error))")
            addFailed = true
        }
    }
}
