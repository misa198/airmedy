import SwiftUI
import UniformTypeIdentifiers

struct PlaylistDetailView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @AppStorage("trackTable.compact") private var compact = false
    @State private var playlist: Playlist?
    @State private var tracks: [Track] = []
    @State private var duration = 0
    @State private var rows: [Track] = []
    @State private var options = TrackTableOptions(visible: [.artist, .album, .duration])
    @State private var query = ""
    @State private var error: String?
    @State private var missing = false
    @State private var menuOpen = false
    @State private var revision = 0
    @State private var loadedRevision = 0
    @State private var libraryRevision: Int?
    @State private var retry = 0
    @State private var artwork: [CGImage?] = []
    @State private var artworkColor: Color?
    @State private var selectingCover = false
    @State private var coverEdit: CoverEdit?
    @State private var coverError: String?

    let playlistID: String
    let playlists: PlaylistService
    let library: LibraryService
    let player: PlaybackModel
    let browser: PlaylistBrowserModel
    @Binding var favoritesPinned: Bool
    @Binding var destination: SidebarDestination

    private var displaysPlaylistOrder: Bool { query.isEmpty && options.sort == nil }
    private var canReorder: Bool {
        guard let playlist else { return false }
        return !playlist.isSmart && !playlist.isFavorites && displaysPlaylistOrder && tracks.count > 1
    }

    var body: some View {
        let load = LoadRequest(revision: revision, libraryRevision: libraryRevision, retry: retry)
        let filter = FilterRequest(tracks: tracks, query: query, options: options, locale: locale)
        let artworkKeys: [String] = playlist.map { playlist in
            if let key = playlist.artworkKey, !key.isEmpty { return [key] }
            return PlaylistCoverRequest.fallbackKeys(in: tracks)
        } ?? []
        let theme = ThemeRequest(customKey: playlist?.artworkKey, albumID: tracks.lazy.compactMap(\.albumID).first,
                                 libraryRevision: libraryRevision)
        let displayedTracks = displaysPlaylistOrder ? tracks : rows
        VStack(spacing: 0) {
            DetailHeader(identifier: "playlistDetail", query: $query, artworkColor: artworkColor,
                         goBack: { destination = .allPlaylists }) {
                if let playlist { hero(playlist) }
            }

            if let error {
                VStack(spacing: 12) {
                    Text(verbatim: error).foregroundStyle(palette.muted)
                    Button("storage.retry") { retry += 1 }
                }
                .frame(maxHeight: .infinity)
            } else if missing {
                EmptyPlaceholder(systemImage: "music.note.list", message: "library.no_playlists")
                    .frame(maxHeight: .infinity)
            } else if playlist == nil {
                Color.clear.frame(maxHeight: .infinity)
            } else if displayedTracks.isEmpty {
                EmptyPlaceholder(systemImage: "music.note", message: query.isEmpty ? "library.no_tracks" : "library.no_results")
                    .frame(maxHeight: .infinity)
            } else {
                trackTable(displayedTracks)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: artworkKeys) { await loadArtwork(artworkKeys) }
        .task(id: theme) { await loadTheme(theme) }
        .task(id: coverEdit) {
            if let coverEdit { await applyCoverEdit(coverEdit) }
        }
        .fileImporter(isPresented: $selectingCover, allowedContentTypes: [.jpeg, .png]) { result in
            switch result {
            case .success(let url): coverEdit = .replace(url)
            case .failure(let error): coverError = error.localizedDescription
            }
        }
        .alert("common.error", isPresented: Binding(
            get: { coverError != nil }, set: { if !$0 { coverError = nil } }
        )) {
            Button("common.ok") { coverError = nil }
        } message: {
            Text(verbatim: coverError ?? "")
        }
        .task(id: load) {
            if load.revision > 0 { await reload() }
        }
        .task(id: filter) {
            guard !filter.query.isEmpty || filter.options.sort != nil else {
                rows = filter.tracks
                return
            }
            let result = try? await TrackTableOptions.display(filter.tracks, query: filter.query,
                                                               sort: filter.options.sort, descending: filter.options.descending,
                                                               locale: filter.locale)
            if let result, !Task.isCancelled { rows = result }
        }
        .task {
            let changes = await playlists.changes()
            revision += 1
            for await change in changes {
                switch change {
                case .playlists: revision += 1
                case .tracks(let id), .rules(let id):
                    if id == playlistID { revision += 1 }
                }
            }
        }
        .task {
            for await change in await library.favoriteChanges() {
                if playlist?.isFavorites == true || playlist?.smartConfig?.dependsOnFavorites == true
                    || playlist == nil || tracks.contains(where: { $0.id == change.trackID }) {
                    revision += 1
                }
            }
        }
        .task {
            for await snapshot in await library.updates() where !snapshot.busy {
                libraryRevision = snapshot.revision
            }
        }
    }

    private func trackTable(_ displayedTracks: [Track]) -> some View {
        let move: ((Track, Track?, Track?) async -> Bool)?
        if canReorder {
            move = { track, previous, next in await moveTrack(track, previous, next) }
        } else {
            move = nil
        }
        return TrackTable(tracks: displayedTracks, model: player, library: library, compact: compact, options: $options,
                          isQueue: false, playlists: playlists, playlist: playlist, orderRevision: loadedRevision, move: move,
                          open: { destination = $0 })
            .padding(.horizontal, 8)
    }

    private func hero(_ playlist: Playlist) -> some View {
        DetailHero(title: Text(verbatim: playlist.displayName(locale: locale)), artwork: artwork,
                   placeholder: playlist.symbol, titleLineLimit: 1, artworkScale: DetailHeroMetrics.compactArtworkScale,
                   trackCount: tracks.count, duration: duration, canPlay: !tracks.isEmpty,
                   play: { player.playPlaylist(playlistID, playlists: playlists) },
                   shuffle: { player.playPlaylist(playlistID, playlists: playlists, shuffled: true) },
                   editCover: { selectingCover = true },
                   removeCover: playlist.artworkKey == nil ? nil : { coverEdit = .remove },
                   coverBusy: coverEdit != nil || selectingCover) {
            if !playlist.description.isEmpty {
                Text(verbatim: playlist.description)
                    .foregroundStyle(palette.muted)
                    .lineLimit(2)
                    .help(playlist.description)
            }
        } menuButton: {
            if playlist.isSmart && !playlist.isFavorites {
                LiquidGlassIconButton(title: "context_menu.edit_rules", systemImage: "sparkles") {
                    browser.dialog = .editSmart(playlist)
                }
                .accessibilityIdentifier("playlistDetail.editRules")
            }
            LiquidGlassIconButton(title: "track_table.actions", systemImage: "ellipsis") { menuOpen = true }
                .accessibilityIdentifier("playlistDetail.actions")
                .liquidGlassMenuPopover(isPresented: $menuOpen, items: playlistMenuItems(
                    playlist, player: player, playlists: playlists, browser: browser, favoritesPinned: $favoritesPinned,
                    locale: locale
                ))
        }
    }

    private func loadArtwork(_ keys: [String]) async {
        guard !Task.isCancelled else { return }
        var images: [CGImage?] = []
        for key in keys {
            let data = try? await library.artwork(for: key, size: .medium)
            let image: CGImage? = if let data { await LibraryCellArtwork.decode(data) } else { nil }
            guard !Task.isCancelled else { return }
            images.append(image)
        }
        artwork = images
    }

    private func loadTheme(_ request: ThemeRequest) async {
        var colors: ThemeColors?
        if let key = request.customKey { colors = try? await player.artworkColors(for: key) }
        if colors == nil, !Task.isCancelled, let id = request.albumID,
           let album = try? await library.album(id: id), !album.artworkKey.isEmpty {
            colors = try? await player.artworkColors(for: album.artworkKey)
        }
        if !Task.isCancelled { artworkColor = colors.flatMap { ThemeColor($0.dominant)?.color } }
    }

    private func applyCoverEdit(_ edit: CoverEdit) async {
        do {
            switch edit {
            case .replace(let url): try await playlists.setArtwork(id: playlistID, file: url)
            case .remove: try await playlists.removeArtwork(id: playlistID)
            }
        } catch {
            if !Task.isCancelled { coverError = error.localizedDescription }
        }
        if !Task.isCancelled { coverEdit = nil }
    }

    private enum CoverEdit: Equatable {
        case replace(URL)
        case remove
    }

    private struct ThemeRequest: Equatable {
        let customKey: String?
        let albumID: String?
        let libraryRevision: Int?
    }

    private func moveTrack(_ track: Track, _ previous: Track?, _ next: Track?) async -> Bool {
        guard canReorder else { return false }
        do {
            try await playlists.moveTrack(id: playlistID, trackID: track.id, after: previous?.id, before: next?.id)
            return true
        } catch {
            player.errorMessage = error.localizedDescription
            return false
        }
    }

    private func reload() async {
        do {
            let playlist = try await playlists.playlist(id: playlistID)
            let tracks: [Track]
            do {
                tracks = try await playlists.tracks(id: playlistID)
            } catch PlaylistError.invalidRule {
                try Task.checkCancellation()
                self.playlist = playlist
                self.tracks = []
                duration = 0
                missing = false
                error = PlaylistError.invalidRule.localizedDescription
                return
            }
            try Task.checkCancellation()
            self.playlist = playlist
            self.tracks = tracks
            loadedRevision += 1
            duration = tracks.reduce(0) { $0 + $1.duration }
            missing = false
            error = nil
        } catch PlaylistError.notFound {
            guard !Task.isCancelled else { return }
            missing = true
            playlist = nil
            tracks = []
            duration = 0
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private struct LoadRequest: Equatable {
        let revision: Int
        let libraryRevision: Int?
        let retry: Int
    }

    private struct FilterRequest: Equatable {
        let tracks: [Track]
        let query: String
        let options: TrackTableOptions
        let locale: Locale
    }
}
