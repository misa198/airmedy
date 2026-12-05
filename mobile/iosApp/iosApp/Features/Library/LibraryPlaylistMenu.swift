import OSLog
import SwiftUI

struct LibraryPlaylistMenu<Content: View>: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(\.locale) private var locale

    let playlist: LibraryPlaylist
    @Binding var state: LibraryPlaylistMenuState
    /// Offered only by the playlist detail, which owns the reorder mode.
    var onReorder: (() -> Void)?
    @ViewBuilder let content: (@escaping () -> [LibraryMenuItem]) -> Content

    var body: some View {
        content { items }
    }

    private var items: [LibraryMenuItem] {
        var items: [LibraryMenuItem] = []
        if let playback, !playlist.tracks.isEmpty {
            items += LibraryQueueActions.items(playback: playback, trackIDs: playlist.trackIDs, locale: locale)
        }
        if syncModel != nil, let onReorder, playlist.canReorder, playlist.tracks.count > 1 {
            items.append(.section([
                .action("playlist_reorder", "arrow.up.arrow.down", locale: locale, perform: onReorder)
            ]))
        }
        if syncModel != nil, !playlist.isSmart {
            var editing: [LibraryMenuItem] = []
            if !playlist.syncFailed {
                editing.append(.action("playlist_edit", "pencil", locale: locale) { state.editing = playlist })
            }
            if !playlist.isFavorites {
                editing.append(.action("playlist_delete", "trash", locale: locale, destructive: true) {
                    state.deleting = playlist
                })
            }
            if !editing.isEmpty { items.append(.section(editing)) }
        }
        return items
    }
}

struct LibraryPlaylistMenuState {
    var editing: LibraryPlaylist?
    var deleting: LibraryPlaylist?
}

struct LibraryPlaylistMenuPresentation: ViewModifier {
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Binding var state: LibraryPlaylistMenuState
    var onEdited: (() async -> Void)?
    var onDeleted: () -> Void = {}

    @State private var deleteFailed = false

    func body(content: Content) -> some View {
        let confirmingDelete = Binding(
            get: { state.deleting != nil },
            set: { if !$0 { state.deleting = nil } }
        )
        content
            .sheet(item: $state.editing) { playlist in
                LibraryPlaylistEditor(playlist: playlist) { _ in await onEdited?() }
            }
            .alert("playlist_delete_confirm_title", isPresented: confirmingDelete, presenting: state.deleting) { playlist in
                Button("playlist_delete", role: .destructive) {
                    guard let syncModel else { return }
                    Task {
                        do {
                            try await syncModel.deletePlaylist(id: playlist.id)
                            onDeleted()
                        } catch {
                            Log.sync.error("Unable to delete playlist: \(String(describing: error))")
                            deleteFailed = true
                        }
                    }
                }
                Button("cancel", role: .cancel) {}
            } message: { playlist in
                if !playlist.syncFailed { Text("playlist_delete_confirm_description") }
            }
            .alert("playlist_delete_error", isPresented: $deleteFailed) {
                Button("ok", role: .cancel) {}
            }
    }
}
