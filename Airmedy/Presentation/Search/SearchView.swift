import AppKit
import SwiftUI

/// Desktop `frontend/src/views/SearchView.vue`.
struct SearchView: View {
    @Environment(\.openTrackInfo) private var openTrackInfo
    @Environment(\.createPlaylistFromTracks) private var createPlaylist
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var inputFocused: Bool
    @State private var text: String
    @State private var presenter = LiquidGlassContextMenuPresenter()
    @State private var artwork = SearchArtworkCache()
    let model: SearchModel
    let search: SearchService
    let library: LibraryService
    let player: PlaybackModel
    let playlists: PlaylistService?
    let open: (SidebarDestination) -> Void

    init(model: SearchModel, search: SearchService, library: LibraryService, player: PlaybackModel,
         playlists: PlaylistService?, open: @escaping (SidebarDestination) -> Void) {
        self.model = model
        self.search = search
        self.library = library
        self.player = player
        self.playlists = playlists
        self.open = open
        _text = State(initialValue: model.query)
    }


    private var fetch: @Sendable (String) async throws -> SearchResults {
        { [search] in try await search.search($0) }
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 0) {
                LiquidGlassInput(placeholder: "library.search_placeholder", text: $text, kind: .search,
                                 focus: $inputFocused, fieldIdentifier: "search.input")
                    .frame(maxWidth: 576)
                    .padding(.horizontal, 32)
                    .padding(.top, 32)
                    .padding(.bottom, 16)
                content(width: max(0, geometry.size.width - 64))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .animation(nil, value: geometry.size.width)
        }
        .onChange(of: text) { _, value in model.search(value) { [search] in try await search.search($0) } }
        .onAppear {
            DispatchQueue.main.async { inputFocused = true }
        }
        .onDisappear { presenter.closeImmediately() }
        .task {
            // Results are a stored response; re-run the query after library or playlist changes.
            for await snapshot in await library.updates() {
                guard !Task.isCancelled else { return }
                if !snapshot.busy && snapshot.phase == .complete { await model.refresh(using: fetch) }
            }
        }
        .task {
            guard let playlists else { return }
            for await _ in await playlists.changes() {
                guard !Task.isCancelled else { return }
                await model.refresh(using: fetch)
            }
        }
        .task {
            for await _ in await library.favoriteChanges() {
                guard !Task.isCancelled else { return }
                await model.refresh(using: fetch)
            }
        }
    }

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        if model.trimmedQuery.isEmpty {
            message(symbol: "magnifyingglass", title: "library.search_placeholder", detail: "library.search_description")
        } else if let results = model.results, !results.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 64) {
                    sections(results, width: width)
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 16)
            }
            .accessibilityIdentifier("search.results")
        } else if model.loading {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .padding(.top, 64)
                .accessibilityLabel(Text("storage.loading"))
        } else if model.failed {
            VStack(spacing: 12) {
                Label("library.error.title", systemImage: "exclamationmark.circle")
                Button("storage.retry") { Task { await model.refresh(using: fetch) } }
            }
            .foregroundStyle(palette.muted)
            .frame(maxWidth: .infinity)
            .padding(.top, 64)
            .accessibilityIdentifier("search.error")
        } else {
            message(symbol: "music.note", title: "library.no_results", detail: "library.try_different_search")
                .accessibilityIdentifier("search.empty")
        }
    }

    private func message(symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(palette.text.opacity(0.3))
                .frame(width: 80, height: 80)
                .background(palette.text.opacity(0.03), in: RoundedRectangle(cornerRadius: 24))
                .padding(.bottom, 16)
                .accessibilityHidden(true)
            Text(title)
                .font(.title2.weight(.semibold))
            Text(detail)
                .foregroundStyle(palette.muted)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 64)
    }

    @ViewBuilder
    private func sections(_ results: SearchResults, width: CGFloat) -> some View {
        if !results.tracks.isEmpty {
            PagedCarousel(title: "library.tracks", symbol: "music.note", items: results.tracks, width: width, rows: 3,
                         minimumCardWidth: 216, rowSpacing: 16, cardHeight: { _ in 64 }, iconStyle: .neutral) { track in
                SearchTrackRow(track: track, library: library, cache: artwork) {
                    player.playTableTracks(results.tracks.map(\.id), start: track.id)
                } menu: { point in
                    let actions = TrackContextMenu.Actions(track: track, selection: [track], model: player,
                                                           allowsFavorites: true, open: open, openTrackInfo: openTrackInfo)
                    TrackContextMenu.present(actions, playlists: playlists, createPlaylist: createPlaylist?.handler, at: point,
                                             palette: palette, locale: locale, reduceMotion: reduceMotion, using: presenter)
                }
            }
            .accessibilityIdentifier("search.tracks")
        }
        if !results.albums.isEmpty {
            PagedCarousel(title: "library.albums", symbol: "opticaldisc", items: results.albums, width: width, rows: 1,
                         minimumCardWidth: 176, cardHeight: { $0 + 52 }, iconStyle: .neutral) { album in
                SearchCard(title: album.title,
                           subtitle: album.artists.map(\.name).joined(separator: ", "),
                           artwork: .key(album.artworkKey), symbol: "opticaldisc", library: library, cache: artwork) {
                    open(.album(album.id, album.title))
                }
            }
            .accessibilityIdentifier("search.albums")
        }
        if !results.artists.isEmpty {
            PagedCarousel(title: "library.artists", symbol: "person", items: results.artists, width: width, rows: 1,
                         minimumCardWidth: 176, cardHeight: { $0 + 32 }, iconStyle: .neutral) { artist in
                SearchCard(title: artist.name, artwork: .key(artist.artworkKey), symbol: "person",
                           circular: true, library: library, cache: artwork) {
                    open(.artist(artist.id, artist.name))
                }
            }
            .accessibilityIdentifier("search.artists")
        }
        if !results.playlists.isEmpty {
            PagedCarousel(title: "library.playlists", symbol: "music.note.list", items: results.playlists, width: width,
                         rows: 1, minimumCardWidth: 176, cardHeight: { $0 + 32 }, iconStyle: .neutral) { playlist in
                let mosaic = (results.playlistTracks[playlist.id] ?? []).map(\.artworkKey).filter { !$0.isEmpty }
                SearchCard(title: playlist.name,
                           artwork: playlist.artworkKey.map(SearchArtwork.Source.key) ?? .mosaic(mosaic),
                           symbol: "music.note.list", library: library, cache: artwork) {
                    open(.playlist(playlist.id))
                }
            }
            .accessibilityIdentifier("search.playlists")
        }
        if !results.composers.isEmpty {
            PagedCarousel(title: "library.composers", symbol: SidebarDestination.composers.symbol, items: results.composers,
                         width: width, rows: 1, minimumCardWidth: 176, cardHeight: { $0 + 32 }, iconStyle: .neutral) { composer in
                SearchCard(title: composer.name, artwork: .mosaic([]), symbol: SidebarDestination.composers.symbol,
                           library: library, cache: artwork) {
                    // shortcut: composer detail is not ported; this opens the composer explorer.
                    open(.composers)
                }
            }
            .accessibilityIdentifier("search.composers")
        }
    }
}

private struct SearchTrackRow: View {
    @Environment(\.themePalette) private var palette
    @State private var hovering = false
    let track: Track
    let library: LibraryService
    let cache: SearchArtworkCache
    let play: () -> Void
    let menu: (CGPoint) -> Void

    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                SearchArtwork(source: .key(track.artworkKey), symbol: "music.note", size: .small, library: library, cache: cache)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.separator, lineWidth: 1))
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title.isEmpty ? URL(fileURLWithPath: track.path).lastPathComponent : track.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(track.artists.isEmpty ? track.rawArtistNames : track.artists.map(\.name).joined(separator: ", "))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(palette.text.opacity(hovering ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .overlay { ContextClickTarget(open: menu).accessibilityHidden(true) }
        .accessibilityAction(named: Text("track_table.actions")) {
            menu(NSEvent.mouseLocation)
        }
        .accessibilityIdentifier("search.track.\(track.id)")
    }
}

private struct SearchCard: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let title: String
    var subtitle = ""
    let artwork: SearchArtwork.Source
    let symbol: String
    var circular = false
    let library: LibraryService
    let cache: SearchArtworkCache
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: circular ? .center : .leading, spacing: 4) {
                SearchArtwork(source: artwork, symbol: symbol, size: .medium, library: library, cache: cache)
                    .aspectRatio(1, contentMode: .fit)
                    .scaleEffect(hovering && !reduceMotion ? 1.05 : 1)
                    // Same cover shape as Home and Recently Added cards: 14 pt corners, inner 1 pt border.
                    .clipShape(circular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 14)))
                    .overlay {
                        if circular {
                            Circle().strokeBorder(palette.separator, lineWidth: 1)
                        } else {
                            RoundedRectangle(cornerRadius: 14).strokeBorder(palette.separator, lineWidth: 1)
                        }
                    }
                    .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.3), value: hovering)
                    .padding(.bottom, 8)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.text)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: circular ? .top : .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(Text(subtitle.isEmpty ? title : "\(title), \(subtitle)"))
    }
}

/// Decoded artwork shared by every result card, so paging shows seen artwork immediately.
final class SearchArtworkCache {
    private let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    func image(_ key: String, size: ArtworkSize) -> NSImage? { images.object(forKey: "\(size.rawValue):\(key)" as NSString) }
    func store(_ image: NSImage, key: String, size: ArtworkSize) { images.setObject(image, forKey: "\(size.rawValue):\(key)" as NSString) }
}

private struct SearchArtwork: View {
    enum Source: Equatable {
        case key(String)
        /// Up to four track artworks (desktop playlist cards).
        case mosaic([String])
    }

    @Environment(\.themePalette) private var palette
    @State private var loaded: (keys: [String], images: [NSImage]) = ([], [])
    let source: Source
    let symbol: String
    let size: ArtworkSize
    let library: LibraryService
    let cache: SearchArtworkCache

    private var keys: [String] {
        switch source {
        case .key(let key): key.isEmpty ? [] : [key]
        case .mosaic(let keys): Array(keys.prefix(4))
        }
    }

    /// Artwork for the current keys only; cached images render in the first frame of a new page.
    private var images: [NSImage] {
        if loaded.keys == keys { return loaded.images }
        let cached = keys.compactMap { cache.image($0, size: size) }
        return cached.count == keys.count ? cached : []
    }

    var body: some View {
        // No GeometryReader: content must stay inside the frame that page transitions offset.
        let images = self.images
        Color.clear
            .overlay {
                if images.count >= 4 {
                    Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach(0..<2, id: \.self) { row in
                            GridRow {
                                ForEach(0..<2, id: \.self) { column in tile(images[row * 2 + column]) }
                            }
                        }
                    }
                } else if let image = images.first {
                    tile(image)
                } else {
                    Image(systemName: symbol)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.light)
                        .foregroundStyle(palette.muted)
                        .scaleEffect(0.3)
                }
            }
            .clipped()
            .background(palette.text.opacity(0.05))
            .accessibilityHidden(true)
            .task(id: keys) {
                let keys = self.keys
                guard loaded.keys != keys else { return }
                var result: [NSImage] = []
                for key in keys {
                    if let image = cache.image(key, size: size) {
                        result.append(image)
                        continue
                    }
                    do {
                        // The cache returns bounded sm/md variants, read off the main actor.
                        guard let data = try await library.artwork(for: key, size: size),
                              let image = NSImage(data: data) else { continue }
                        cache.store(image, key: key, size: size)
                        result.append(image)
                    } catch {
                        if Task.isCancelled { return }
                    }
                }
                guard !Task.isCancelled else { return }
                loaded = (keys, result)
            }
    }

    private func tile(_ image: NSImage) -> some View {
        Color.clear
            .overlay { Image(nsImage: image).resizable().scaledToFill() }
            .clipped()
    }
}
