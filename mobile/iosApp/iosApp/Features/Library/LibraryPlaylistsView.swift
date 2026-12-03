import OSLog
import SwiftUI

struct LibraryPlaylistsView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    @State private var playlists: [LibraryPlaylist]?
    @State private var loadFailed = false

    var body: some View {
        List {
            ForEach(playlists ?? []) { playlist in
                NavigationLink(value: playlist.id) {
                    HStack(spacing: 12) {
                        LibraryPlaylistArtwork(playlist: playlist, maxPixelSize: 240, cornerRadius: 10, placeholderSize: 26)
                            .frame(width: 72)
                        playlist.title
                            .font(.body.weight(.semibold))
                            .foregroundStyle(colors.textMain)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Color.clear)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                .listRowSeparator(playlist.id == playlists?.first?.id ? .hidden : .visible, edges: .top)
                .listRowSeparator(playlist.id == playlists?.last?.id ? .hidden : .visible, edges: .bottom)
                .contextMenu {
                    if let playback, !playlist.tracks.isEmpty {
                        let ids = playlist.trackIDs
                        let queued = Set(playback.snapshot.queue.trackIDs)
                        LibraryQueueActions(trackIDs: ids, showAddToQueue: ids.contains { !queued.contains($0) })
                    }
                }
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
        .navigationDestination(for: String.self) { id in
            LibraryPlaylistDetailView(playlist: playlists?.first { $0.id == id }, isLoading: playlists == nil && !loadFailed)
        }
        .accessibilityIdentifier("screen.library.playlists")
        .task(id: [syncModel?.libraryRevision, syncModel?.playlistRevision]) { await loadPlaylists() }
    }

    private func loadPlaylists() async {
        loadFailed = false
        do {
            let loaded = try await syncModel?.libraryPlaylists() ?? []
            try Task.checkCancellation()
            playlists = loaded
        } catch {
            guard !Task.isCancelled else { return }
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
