import OSLog
import SwiftUI

struct LibraryPlaylistsView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(SyncModel.self) private var syncModel: SyncModel?

    @State private var playlists: [LibraryPlaylist]?
    @State private var loadFailed = false
    @State private var loadedPlaylistRevision: Int?
    @State private var showCreatePlaylist = false
    @State private var createdPlaylistID: String?
    @State private var selectedPlaylistID: String?
    @State private var menu = LibraryPlaylistMenuState()

    var body: some View {
        List {
            ForEach(playlists ?? []) { playlist in
                playlistRow(playlist)
                    .listRowBackground(Color.clear)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                    .listRowSeparator(playlist.id == playlists?.first?.id ? .hidden : .visible, edges: .top)
                    .listRowSeparator(playlist.id == playlists?.last?.id ? .hidden : .visible, edges: .bottom)
                    .accessibilityIdentifier("library.playlists.\(playlist.id)")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background)
        .overlay {
            if loadFailed {
                ContentUnavailableView("library_playlists_load_error", systemImage: "exclamationmark.triangle")
            } else if let playlists, playlists.isEmpty {
                ContentUnavailableView("playlists_empty_title", systemImage: "music.note.list",
                                       description: Text("playlists_empty_description"))
            } else if playlists == nil {
                ProgressView()
            }
        }
        .navigationTitle(Text("library_playlists"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if syncModel != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("playlist_create", systemImage: "plus") { showCreatePlaylist = true }
                        .labelStyle(.iconOnly)
                        .tint(colors.textMain)
                        .foregroundStyle(colors.textMain)
                        .accessibilityIdentifier("library.playlists.create")
                }
            }
        }
        .sheet(isPresented: $showCreatePlaylist, onDismiss: {
            selectedPlaylistID = createdPlaylistID
            createdPlaylistID = nil
        }) {
            LibraryPlaylistEditor { createdPlaylistID = $0 }
        }
        .modifier(LibraryPlaylistMenuPresentation(state: $menu))
        .navigationDestination(item: $selectedPlaylistID, destination: playlistDetail)
        .accessibilityIdentifier("screen.library.playlists")
        .task(id: [syncModel?.libraryRevision, syncModel?.playlistRevision]) { await loadPlaylists() }
    }

    @ViewBuilder
    private func playlistRow(_ playlist: LibraryPlaylist) -> some View {
        let button = Button {
            selectedPlaylistID = playlist.id
        } label: {
            playlistRowLabel(playlist)
        }
        .buttonStyle(.plain)

        if playlist.isSmart && playlist.tracks.isEmpty {
            button
        } else {
            LibraryPlaylistMenu(playlist: playlist, state: $menu) { items in
                LibraryContextMenu(items: items) {
                    button
                } preview: {
                    DiscCardMenuPreview(title: playlist.title) {
                        LibraryPlaylistArtwork(playlist: playlist, maxPixelSize: 264, cornerRadius: 16,
                                               placeholderSize: 32)
                    }
                }
            }
        }
    }

    private func playlistRowLabel(_ playlist: LibraryPlaylist) -> some View {
        HStack(spacing: 12) {
            LibraryPlaylistArtwork(playlist: playlist, maxPixelSize: 240, cornerRadius: 10, placeholderSize: 26)
                .frame(width: 72)
            VStack(alignment: .leading, spacing: 4) {
                playlist.title
                    .font(.body.weight(.semibold))
                    .foregroundStyle(colors.textMain)
                    .lineLimit(2)
                if playlist.syncFailed {
                    Label("playlist_sync_failed", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(colors.textMuted)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(colors.textMuted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }

    private func playlistDetail(_ id: String) -> some View {
        LibraryPlaylistDetailView(
            playlist: playlists?.first { $0.id == id },
            isLoading: !loadFailed && (playlists == nil || loadedPlaylistRevision != syncModel?.playlistRevision),
            onEdited: loadPlaylists
        )
        // The list's own task pauses while the detail covers it; reload for edits made in the detail.
        .task(id: [syncModel?.libraryRevision, syncModel?.playlistRevision]) { await loadPlaylists() }
    }

    private func loadPlaylists() async {
        let revision = syncModel?.playlistRevision
        let libraryRevision = syncModel?.libraryRevision
        loadFailed = false
        do {
            let loaded = try await syncModel?.libraryPlaylists() ?? []
            try Task.checkCancellation()
            guard revision == syncModel?.playlistRevision, libraryRevision == syncModel?.libraryRevision else { return }
            playlists = loaded
            loadedPlaylistRevision = revision
        } catch {
            guard !Task.isCancelled, revision == syncModel?.playlistRevision,
                  libraryRevision == syncModel?.libraryRevision else { return }
            playlists = nil
            loadFailed = true
            Log.sync.error("Unable to load playlists: \(String(describing: error))")
        }
    }
}

extension LibraryPlaylist {
    var title: Text { isFavorites ? Text("library_favorites") : Text(name) }
}

#Preview {
    NavigationStack {
        LibraryPlaylistsView()
    }
    .airmedyTheme(.system)
}
