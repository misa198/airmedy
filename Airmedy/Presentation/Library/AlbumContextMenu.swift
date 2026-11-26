import SwiftUI

struct AlbumContextMenu: View {
    @State private var manualPlaylists: [Playlist]?
    let album: Album
    let player: PlaybackModel
    let playlists: PlaylistService?
    var drawsSurface = true
    let createPlaylist: () -> Void
    let close: () -> Void

    var body: some View {
        LiquidGlassContextMenuItems(items: [
            .init(title: "player.play", icon: "play") { player.playAlbum(album.id) },
            .init(title: "player.shuffle", icon: "shuffle") { player.playAlbum(album.id, shuffled: true) },
            .init(title: "context_menu.play_next", icon: "text.line.first.and.arrowtriangle.forward") {
                player.enqueueAlbum(album.id, next: true)
            },
            .init(title: "context_menu.add_to_queue", icon: "text.badge.plus") {
                player.enqueueAlbum(album.id, next: false)
            },
            .init(title: "context_menu.add_to_favorites", icon: "star", dividerBefore: true) {
                player.favoriteAlbum(album.id)
            },
            .init(title: "context_menu.add_to_playlist", icon: "music.note.list", isEnabled: playlists != nil,
                  submenu: playlistActions),
        ], drawsSurface: drawsSurface, close: close)
        .task {
            guard let playlists else { return }
            do {
                let result = try await playlists.playlists().filter { !$0.isFavorites && !$0.isSmart }
                if !Task.isCancelled { manualPlaylists = result }
            } catch {
                if !Task.isCancelled { player.errorMessage = error.localizedDescription }
            }
        }
    }

    private var playlistActions: [LiquidGlassContextMenu.Item] {
        guard let playlists else { return [] }
        var items: [LiquidGlassContextMenu.Item] = [
            .init(title: "sidebar.new_playlist", icon: "plus", action: createPlaylist),
        ]
        guard let manualPlaylists else { return items }
        if manualPlaylists.isEmpty {
            items.append(.init(title: "context_menu.no_playlists", icon: "music.note.list",
                               isEnabled: false, dividerBefore: true))
        }
        for playlist in manualPlaylists {
            items.append(.init(title: "\(playlist.name)", icon: "music.note.list", dividerBefore: items.count == 1) {
                player.addAlbum(album.id, to: playlist.id, playlists: playlists)
            })
        }
        return items
    }
}

struct CreateAlbumPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @State private var name = ""
    @State private var createdPlaylistID: String?
    @State private var saving = false
    @State private var error: String?

    let albumID: String
    let player: PlaybackModel
    let playlists: PlaylistService

    var body: some View {
        AppModal(title: "sidebar.new_playlist") {
            AppTextField(label: "sidebar.playlist_name", text: $name, showsLabel: false, autoFocus: true)
                .disabled(saving || createdPlaylistID != nil)
            if let error { Text(verbatim: error).foregroundStyle(palette.muted) }
            if saving {
                ProgressView().frame(maxWidth: .infinity)
            }
        } actions: {
            AppButton(title: "common.cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(saving)
            let confirm: LocalizedStringKey = createdPlaylistID == nil ? "common.create" : "storage.retry"
            AppButton(title: confirm, prominent: true) { saving = true }
                .keyboardShortcut(.defaultAction)
                .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .interactiveDismissDisabled(saving)
        .task(id: saving) {
            guard saving else { return }
            await save()
        }
    }

    private func save() async {
        error = nil
        defer { saving = false }
        do {
            let tracks = try await player.albumSelection(albumID)
            try Task.checkCancellation()
            if createdPlaylistID == nil {
                createdPlaylistID = try await playlists.create(name: name.trimmingCharacters(in: .whitespacesAndNewlines)).id
            }
            if let createdPlaylistID {
                try await playlists.addTracks(id: createdPlaylistID, trackIDs: tracks.map(\.id))
            }
            dismiss()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
