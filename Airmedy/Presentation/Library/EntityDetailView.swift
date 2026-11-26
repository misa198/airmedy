import SwiftUI

struct EntityDetailView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.createPlaylistFromTracks) private var createPlaylist
    @State private var details: LibraryEntityDetails?
    @State private var grouped: GroupedAlbumTracks?
    @State private var artwork: CGImage?
    @State private var artworkColor: Color?
    @State private var favorites: [String: Bool] = [:]
    @State private var loaded = false
    @State private var error: String?
    @State private var retry = 0
    @State private var menuOpen = false

    let kind: LibraryEntityKind
    let id: String
    let name: String
    let model: PlaybackModel
    let library: LibraryService
    let playlists: PlaylistService?
    let open: (SidebarDestination) -> Void

    var body: some View {
        let artworkKey = details?.artworkKey ?? ""
        VStack(spacing: 0) {
            DetailHeader(identifier: kind.detailIdentifier, artworkColor: artworkColor) {
                if let details, let grouped { hero(details, grouped: grouped) }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.separator).frame(height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            if let error, !loaded {
                VStack(spacing: 12) {
                    Text(verbatim: error).foregroundStyle(palette.muted)
                    Button("storage.retry") { retry += 1 }
                }
                .frame(maxHeight: .infinity)
            } else if !loaded {
                ProgressView().controlSize(.large).frame(maxHeight: .infinity)
            } else if let grouped, !grouped.rows.isEmpty {
                GroupedAlbumTracksView(content: grouped, model: model, library: library, playlists: playlists,
                                       favorites: favorites, open: open)
            } else {
                EmptyPlaceholder(systemImage: "music.note", message: "library.no_tracks")
            }
        }
        .task(id: LoadRequest(retry: retry, locale: locale)) { await observeLibrary() }
        .task(id: artworkKey) { await loadArtwork(artworkKey) }
        .task {
            for await change in await library.favoriteChanges() {
                guard !Task.isCancelled else { return }
                favorites[change.trackID] = change.isFavorite
            }
        }
    }

    private func hero(_ details: LibraryEntityDetails, grouped: GroupedAlbumTracks) -> some View {
        let title = details.name.isEmpty ? name : details.name
        return DetailHero(title: title.isEmpty ? kind.fallbackTitle : Text(verbatim: title),
                          artwork: [artwork], placeholder: kind.symbol, artworkScale: DetailHeroMetrics.compactArtworkScale,
                          trackCount: grouped.trackIDs.count, duration: grouped.duration, albumCount: details.albums.count,
                          artworkCircular: true, showsArtwork: kind == .artists, canPlay: !grouped.trackIDs.isEmpty, play: {
                              if let first = grouped.trackIDs.first { model.playTableTracks(grouped.trackIDs, start: first) }
                          }, shuffle: { model.shuffleTableTracks(grouped.trackIDs) }) {
            EmptyView()
        } menuButton: {
            LiquidGlassIconButton(title: "track_table.actions", systemImage: "ellipsis") { menuOpen = true }
                .disabled(grouped.trackIDs.isEmpty)
                .popover(isPresented: $menuOpen) {
                    let tracks = grouped.groups.flatMap(\.tracks)
                    if let first = tracks.first {
                        let actions = TrackContextMenu.Actions(track: first, selection: tracks, model: model,
                                                               allowsFavorites: false, open: open, openTrackInfo: nil,
                                                               group: .entity)
                        TrackContextMenu(actions: actions, playlists: playlists, createPlaylist: createPlaylist.map { create in
                            {
                                menuOpen = false
                                create.handler(grouped.trackIDs)
                            }
                        }, close: { menuOpen = false }, findLyrics: {}, editMetadata: {})
                            .environment(\.locale, locale)
                    }
                }
        }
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
                let details = try await loadDetails()
                let rows = try await GroupedAlbumTracks.prepare(tracks: details?.tracks ?? [], albums: details?.albums ?? [],
                                                               locale: locale)
                try Task.checkCancellation()
                self.details = details
                grouped = rows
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

    private func loadDetails() async throws -> LibraryEntityDetails? {
        switch kind {
        case .artists: try await library.artistDetails(id: id)
        case .genres: try await library.genreDetails(id: id)
        case .composers: try await library.composerDetails(id: id)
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

    private struct LoadRequest: Equatable {
        let retry: Int
        let locale: Locale
    }
}
