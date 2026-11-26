import SwiftUI

/// Opens the new-playlist dialog seeded with track IDs. Equality is the owning
/// browser's identity so replacing the handler does not invalidate readers.
struct CreatePlaylistFromTracksAction: Equatable {
    let id: ObjectIdentifier
    let handler: ([String]) -> Void

    func callAsFunction(_ trackIDs: [String]) { handler(trackIDs) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension EnvironmentValues {
    @Entry var createPlaylistFromTracks: CreatePlaylistFromTracksAction? = nil
}

struct PlaylistDialog: View {
    enum Operation: Identifiable {
        case create, createSmart, editSmart(Playlist), createFromTracks([String]), importM3U8(M3U8Playlist), rename(Playlist)

        var id: String {
            switch self {
            case .create: "create"
            case .createSmart: "createSmart"
            case .editSmart(let playlist): "editSmart:\(playlist.id)"
            case .createFromTracks: "createFromTracks"
            case .importM3U8: "importM3U8"
            case .rename(let playlist): "rename:\(playlist.id)"
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .create, .createFromTracks: "sidebar.new_playlist"
            case .createSmart: "playlists.smart.new_smart_playlist"
            case .editSmart: "playlists.smart.edit_smart_playlist"
            case .rename: "sidebar.rename_playlist_title"
            case .importM3U8: "sidebar.import_playlist"
            }
        }

        var confirm: LocalizedStringKey {
            switch self {
            case .create, .createSmart, .createFromTracks: "common.create"
            case .editSmart: "common.save"
            case .rename: "sidebar.rename"
            case .importM3U8: "sidebar.import"
            }
        }


    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @State private var name: String
    @State private var saving = false
    @State private var error: String?
    let dialog: Operation
    let playlists: PlaylistService
    let library: LibraryService
    let finished: (Playlist?) -> Void

    init(dialog: Operation, playlists: PlaylistService, library: LibraryService, finished: @escaping (Playlist?) -> Void) {
        self.dialog = dialog
        self.playlists = playlists
        self.library = library
        self.finished = finished
        switch dialog {
        case .rename(let playlist): _name = State(initialValue: playlist.name)
        case .importM3U8(let preview): _name = State(initialValue: preview.name)
        default: _name = State(initialValue: "")
        }
    }

    var body: some View {
        AppModal(title: dialog.title) {
            AppTextField(label: "sidebar.playlist_name", text: $name, showsLabel: false,
                         fieldIdentifier: "playlists.name", autoFocus: true)
                .disabled(saving)
            if let error { Text(verbatim: error).foregroundStyle(palette.muted) }
            if saving { ProgressView().frame(maxWidth: .infinity) }
        } actions: {
            AppButton(title: "common.cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(saving)
            AppButton(title: dialog.confirm, prominent: true) {
                saving = true
            }
            .keyboardShortcut(.defaultAction)
            .disabled(saving || trimmedName.isEmpty)
            .accessibilityIdentifier("playlists.confirm")
        }
        .interactiveDismissDisabled(saving)
        .task(id: saving) {
            if saving { await save() }
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() async {
        error = nil
        do {
            let created: Playlist?
            switch dialog {
            case .createSmart, .editSmart:
                return
            case .create:
                created = try await playlists.create(name: trimmedName)
            case .importM3U8(let preview):
                created = try await playlists.importM3U8(preview, name: trimmedName, library: library)
            case .createFromTracks(let trackIDs):
                _ = try await playlists.create(name: trimmedName, trackIDs: trackIDs)
                created = nil
            case .rename(let playlist):
                let current = try await playlists.playlist(id: playlist.id)
                try await playlists.update(id: current.id, name: trimmedName, description: current.description)
                created = nil
            }
            guard !Task.isCancelled else { return }
            finished(created)
            dismiss()
        } catch {
            if !Task.isCancelled {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}
