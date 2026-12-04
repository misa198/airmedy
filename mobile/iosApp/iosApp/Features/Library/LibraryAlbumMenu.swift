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
    enum Mode {
        case add, track, entityAdd, entityMembership

        var allowsCreation: Bool { self != .add }
        var staysOpen: Bool { self == .entityAdd || self == .entityMembership }

        func hasMembership(trackIDs: [String], playlistTrackIDs: [String]) -> Bool {
            switch self {
            case .track:
                trackIDs.first.map { playlistTrackIDs.contains($0) } ?? false
            case .entityMembership:
                !trackIDs.isEmpty && Set(trackIDs).isSubset(of: Set(playlistTrackIDs))
            case .add, .entityAdd:
                false
            }
        }
    }

    @Environment(\.airmedyColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @State private var playlists: [LibraryPlaylist]?
    @State private var loadFailed = false
    @State private var addFailed = false
    @State private var isAdding = false
    @State private var showCreate = false
    @State private var closeAfterCreation = false
    @State private var addedPlaylistIDs: Set<String> = []
    @State private var loadedRevision: [Int?]?

    let trackIDs: [String]
    var mode: Mode = .add

    private var revision: [Int?] { [syncModel?.libraryRevision, syncModel?.playlistRevision] }
    private var isLoading: Bool { !loadFailed && loadedRevision != revision }

    var body: some View {
        NavigationStack {
            List {
                if mode.allowsCreation {
                    Button("playlist_create", systemImage: "plus") { showCreate = true }
                        .foregroundStyle(colors.textMain)
                }
                ForEach(playlists ?? []) { playlist in
                    let hasMembership = mode.hasMembership(trackIDs: trackIDs, playlistTrackIDs: playlist.trackIDs)
                    let wasAdded = addedPlaylistIDs.contains(playlist.id)
                    let checked = hasMembership || wasAdded
                    Button {
                        Task { await changeMembership(in: playlist.id, isMember: !hasMembership) }
                    } label: {
                        Label {
                            playlist.title
                        } icon: {
                            Image(systemName: checked ? "checkmark" : "music.note.list")
                        }
                        .foregroundStyle(colors.textMain)
                    }
                    .disabled(wasAdded || isLoading)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                }
                if mode.allowsCreation, playlists?.isEmpty == true {
                    Text("library_no_editable_playlists").foregroundStyle(colors.textMuted)
                }
            }
            .disabled(isAdding)
            .overlay {
                if loadFailed {
                    ContentUnavailableView("library_playlists_load_error", systemImage: "exclamationmark.triangle")
                } else if !mode.allowsCreation, playlists?.isEmpty == true {
                    ContentUnavailableView("library_no_editable_playlists", systemImage: "music.note.list")
                } else if isLoading || isAdding {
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
        .sheet(isPresented: $showCreate, onDismiss: {
            if closeAfterCreation { dismiss() }
        }) {
            LibraryPlaylistEditor { id in
                await changeMembership(in: id, isMember: true, createdPlaylist: true)
            }
        }
        .interactiveDismissDisabled(isAdding)
        .tint(colors.textMain)
        .alert(mode == .add ? "library_album_add_error" : "library_track_membership_error",
               isPresented: $addFailed) {
            Button("ok", role: .cancel) {}
        }
        .task(id: revision) {
            let requestedRevision = revision
            loadFailed = false
            do {
                let loaded = try await syncModel?.libraryPlaylists() ?? []
                try Task.checkCancellation()
                guard requestedRevision == revision else { return }
                playlists = loaded.filter { !$0.isFavorites && !$0.isSmart && !$0.syncFailed }
                loadedRevision = requestedRevision
            } catch {
                guard !Task.isCancelled, requestedRevision == revision else { return }
                playlists = nil
                loadFailed = true
                Log.sync.error("Unable to load playlist choices: \(String(describing: error))")
            }
        }
    }

    private func changeMembership(in playlistID: String, isMember: Bool, createdPlaylist: Bool = false) async {
        guard let syncModel, !isAdding else { return }
        isAdding = true
        defer { isAdding = false }
        do {
            try await syncModel.updateTrackMembership(trackIDs, playlistID: playlistID, isMember: isMember)
            if createdPlaylist {
                closeAfterCreation = true
            } else if !mode.staysOpen {
                dismiss()
            } else if mode == .entityAdd {
                addedPlaylistIDs.insert(playlistID)
            }
        } catch {
            Log.sync.error("Unable to update playlist membership: \(String(describing: error))")
            addFailed = true
        }
    }
}
