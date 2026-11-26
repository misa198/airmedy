import SwiftUI

struct AlbumDetailView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("trackTable.compact") private var compact = false
    @State private var album: Album?
    @State private var query = ""
    @State private var rows: [Track]?
    @State private var options = TrackTableOptions(visible: [.artist, .duration])
    @State private var error: String?
    @State private var loaded = false
    @State private var retry = 0
    @State private var menuOpen = false
    @State private var newPlaylist = false
    @State private var presenter = LiquidGlassContextMenuPresenter()
    @State private var artwork: CGImage?
    @State private var artworkColor: Color?

    let albumID: String
    let name: String
    @Binding var destination: SidebarDestination
    let model: PlaybackModel
    let library: LibraryService
    let playlists: PlaylistService?
    let goBack: () -> Void

    var body: some View {
        let artworkKey = album?.artworkKey ?? ""
        let filter = FilterRequest(albumID: album?.id, query: query, tracks: model.albumTracks, sort: options.sort,
                                   descending: options.descending, locale: locale)
        VStack(spacing: 0) {
            DetailHeader(identifier: "albumDetail", query: $query, artworkColor: artworkColor, goBack: goBack) {
                if let album { hero(album) }
            }

            if let error, !loaded {
                VStack(spacing: 12) {
                    Text(verbatim: error).foregroundStyle(palette.muted)
                    Button("storage.retry") { retry += 1 }
                }
                .frame(maxHeight: .infinity)
            } else if !loaded || (album != nil && rows == nil) {
                Color.clear.frame(maxHeight: .infinity)
            } else if album == nil {
                EmptyPlaceholder(systemImage: "opticaldisc", message: "library.no_albums")
                    .frame(maxHeight: .infinity)
            } else if let rows, rows.isEmpty {
                EmptyPlaceholder(systemImage: "music.note", message: query.isEmpty ? "library.no_tracks" : "library.no_results")
                    .frame(maxHeight: .infinity)
            } else if let rows {
                TrackTable(tracks: rows, model: model, library: library, compact: compact, options: $options,
                           isQueue: false, showsArtwork: false, playlists: playlists, open: { destination = $0 })
                    .padding(.horizontal, 8)
            }

            if let copyright = album?.copyright, !copyright.isEmpty {
                Rectangle().fill(palette.separator).frame(height: 1)
                Text(verbatim: copyright)
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: retry) { await observeLibrary() }
        .task(id: artworkKey) { await loadArtwork(artworkKey) }
        .task(id: filter) {
            guard filter.albumID != nil else { return }
            let result = try? await TrackTableOptions.display(filter.tracks, query: filter.query, sort: filter.sort,
                                                               descending: filter.descending, locale: filter.locale,
                                                               includeAlbum: false)
            if let result, !Task.isCancelled { rows = result }
        }
        .onDisappear { presenter.closeImmediately() }
        .sheet(isPresented: $newPlaylist) {
            if let playlists {
                CreateAlbumPlaylistSheet(albumID: albumID, player: model, playlists: playlists)
                    .environment(\.locale, locale)
            }
        }
    }

    private func hero(_ album: Album) -> some View {
        let rows = rows ?? []
        let title = album.title.isEmpty ? name : album.title
        return DetailHero(title: title.isEmpty ? Text("library.unknown_album") : Text(verbatim: title),
                          artwork: [artwork], placeholder: "opticaldisc", year: album.releaseYear,
                          trackCount: model.albumTracks.count,
                          duration: model.albumTracks.reduce(0) { $0 + $1.duration }, canPlay: !rows.isEmpty,
                          play: {
                              if let first = rows.first { model.playTableTracks(rows.map(\.id), start: first.id) }
                          }, shuffle: { model.shuffleTableTracks(rows.map(\.id)) }) {
            artistCredits(album.artists)
                .font(.system(size: 20, weight: .semibold))
                .lineLimit(1)
        } menuButton: {
            LiquidGlassIconButton(title: "track_table.actions", systemImage: "ellipsis") { menuOpen = true }
                .popover(isPresented: $menuOpen) {
                    albumMenu(album, drawsSurface: false) { menuOpen = false }
                        .environment(\.locale, locale)
                }
        }
        .overlay {
            ContextClickTarget { point in
                presenter.present(at: point, reduceMotion: reduceMotion) { [weak presenter] in
                    albumMenu(album, drawsSurface: true) { presenter?.close() }
                        .environment(\.themePalette, palette)
                        .environment(\.locale, locale)
                        .preferredColorScheme(palette.theme.colorScheme)
                }
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func artistCredits(_ artists: [Artist]) -> some View {
        if artists.isEmpty {
            Text("library.unknown_artist")
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(artists) { artist in
                        HStack(spacing: 0) {
                            artistLink(artist)
                                .buttonStyle(.plain)
                            if artist.id != artists.last?.id {
                                Text(verbatim: ",").accessibilityHidden(true)
                            }
                        }
                    }
                }
                Menu {
                    ForEach(artists) { artist in artistLink(artist) }
                } label: {
                    Text(artists.map(\.name).formatted(.list(type: .and).locale(locale)))
                }
            }
        }
    }

    private func artistLink(_ artist: Artist) -> some View {
        Button {
            destination = .artist(artist.id, artist.name)
        } label: {
            Text(verbatim: artist.name)
        }
    }

    private func albumMenu(_ album: Album, drawsSurface: Bool, close: @escaping () -> Void) -> some View {
        AlbumContextMenu(album: album, player: model, playlists: playlists, drawsSurface: drawsSurface,
                         createPlaylist: { newPlaylist = true }, close: close)
    }

    private func observeLibrary() async {
        error = nil
        var lastRevision: Int?
        for await snapshot in await library.updates() {
            guard !Task.isCancelled else { return }
            let finished = !snapshot.busy && [.complete, .cancelled, .failed].contains(snapshot.phase)
            guard lastRevision == nil || (finished && snapshot.revision != lastRevision) else { continue }
            lastRevision = snapshot.revision
            do {
                let album = try await library.album(id: albumID)
                let tracks = album == nil ? [] : try await model.albumSelection(albumID)
                try Task.checkCancellation()
                model.setAlbumTracks(tracks)
                self.album = album
                loaded = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if loaded { model.errorMessage = LibrarySettingsModel.message(error) }
                else { self.error = LibrarySettingsModel.message(error) }
            }
        }
    }

    private func loadArtwork(_ key: String) async {
        artwork = nil
        artworkColor = nil
        guard !key.isEmpty else { return }
        async let colors = try? model.artworkColors(for: key)
        if let data = try? await library.artwork(for: key, size: .medium),
           let image = await LibraryCellArtwork.decode(data), !Task.isCancelled {
            artwork = image
        }
        if let dominant = await colors?.dominant, !Task.isCancelled { artworkColor = ThemeColor(dominant)?.color }
    }

    private struct FilterRequest: Equatable {
        let albumID: String?
        let query: String
        let tracks: [Track]
        let sort: TrackColumn?
        let descending: Bool
        let locale: Locale
    }
}
