import OSLog
import SwiftUI
import UIKit

struct LibraryPlaylistMenu: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(SyncModel.self) private var syncModel: SyncModel?

    let playlist: LibraryPlaylist
    @Binding var state: LibraryPlaylistMenuState

    var body: some View {
        if playback != nil, !playlist.tracks.isEmpty {
            LibraryQueueActions(trackIDs: playlist.trackIDs)
        }
        if syncModel != nil, !playlist.isSmart {
            Section {
                if !playlist.syncFailed {
                    Button("playlist_edit", systemImage: "pencil") { state.editing = playlist }
                }
                if !playlist.isFavorites {
                    Button(role: .destructive) {
                        state.deleting = playlist
                    } label: {
                        Label {
                            Text("playlist_delete")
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
