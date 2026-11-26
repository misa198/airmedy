import SwiftUI
import UniformTypeIdentifiers

@Observable
final class PlaylistBrowserModel {
    private(set) var items: [Playlist]?
    private(set) var error: String?
    var retry = 0
    var query = ""
    var dialog: PlaylistDialog.Operation?
    var playlistToDelete: Playlist?
    private var choosingExport = false
    private(set) var exportRequest: ExportRequest?
    var exportError: String?

    var canExport: Bool { !choosingExport && exportRequest == nil }

    struct ExportRequest: Equatable {
        let playlistID: String
        let url: URL
    }

    func chooseExport(for playlist: Playlist, locale: Locale) {
        guard canExport, !playlist.isFavorites else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: LocalizedStringResource("context_menu.export_playlist", locale: locale))
        let invalidFilenameCharacters = CharacterSet(charactersIn: "/:").union(.controlCharacters)
        let name = playlist.name.components(separatedBy: invalidFilenameCharacters).joined(separator: "_")
        let timestamp = Int(Date().timeIntervalSince1970)
        panel.nameFieldStringValue = "\(name)_\(timestamp).m3u8"
        // The system's M3U playlist type defaults to the .m3u extension.
        panel.allowedContentTypes = [UTType(filenameExtension: "m3u8", conformingTo: .utf8PlainText) ?? .utf8PlainText]
        panel.allowsOtherFileTypes = false
        choosingExport = true
        panel.begin { [weak self] response in
            guard let self else { return }
            self.choosingExport = false
            if response == .OK, let url = panel.url {
                self.exportRequest = ExportRequest(playlistID: playlist.id, url: url)
            }
        }
    }

    func export(_ request: ExportRequest, with service: PlaylistService) async {
        defer { exportRequest = nil }
        do {
            try await service.exportM3U8(id: request.playlistID, to: request.url)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { exportError = error.localizedDescription }
        }
    }

    func pinned(favoritesPinned: Bool) -> [Playlist] {
        (items ?? []).filter { $0.isFavorites ? favoritesPinned : $0.pinnedAt != nil }
            .sorted {
                if $0.isFavorites != $1.isFavorites { return $0.isFavorites }
                if $0.pinnedAt != $1.pinnedAt {
                    return ($0.pinnedAt ?? .distantPast) < ($1.pinnedAt ?? .distantPast)
                }
                return $0.id < $1.id
            }
    }

    func observe(_ service: PlaylistService) async {
        let changes = await service.changes()
        await load(service)
        for await change in changes {
            switch change {
            case .playlists, .rules: await load(service)
            case .tracks: break
            }
        }
    }

    private func load(_ service: PlaylistService) async {
        guard !Task.isCancelled else { return }
        error = nil
        do {
            let items = try await service.playlists()
            try Task.checkCancellation()
            self.items = items
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct PlaylistsView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presenter = LiquidGlassContextMenuPresenter()
    @State private var createMenuOpen = false
    @State private var selectingImport = false
    @State private var importURL: URL?
    @State private var importError: String?
    @State private var rows: [Playlist]?
    @State private var revision: Int?
    @State private var favoritesRevision = 0
    @State private var membershipRevisions: [String: Int] = [:]
    @State private var artwork = NSCache<NSString, CGImage>()

    let browser: PlaylistBrowserModel
    let playlists: PlaylistService
    let library: LibraryService
    let player: PlaybackModel
    @Binding var favoritesPinned: Bool
    @Binding var destination: SidebarDestination

    var body: some View {
        @Bindable var browser = browser
        LibraryPageLayout(title: Text("library.playlists"), separatorOpacity: 0.6) {
            LiquidGlassIconButton(title: "sidebar.new_playlist", systemImage: "plus") { createMenuOpen = true }
                .accessibilityIdentifier("playlists.create")
                .liquidGlassMenuPopover(isPresented: $createMenuOpen, items: [
                    .init(title: "sidebar.new_playlist", icon: "music.note.list") { browser.dialog = .create },
                    .init(title: "playlists.smart.new_smart_playlist", icon: "sparkles") { browser.dialog = .createSmart },
                    .init(title: "sidebar.import_playlist", icon: "square.and.arrow.up", isEnabled: importURL == nil) {
                        selectingImport = true
                    },
                ])
            LiquidGlassInput(placeholder: "library.search_playlists", text: $browser.query, kind: .search,
                             fieldIdentifier: "playlists.search")
                .frame(width: 220)
        } content: {
            if let error = browser.error {
                VStack(spacing: 12) {
                    Text(verbatim: error).foregroundStyle(palette.muted)
                    Button("storage.retry") { browser.retry += 1 }
                }
            } else if let rows {
                if rows.isEmpty {
                    EmptyPlaceholder(systemImage: "music.note.list", message: "library.no_playlists")
                } else {
                    grid(rows)
                }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .fileImporter(isPresented: $selectingImport,
                      allowedContentTypes: ["m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) }) { result in
            switch result {
            case .success(let url): importURL = url
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { importError = error.localizedDescription }
            }
        }
        .task(id: importURL) {
            guard let importURL else { return }
            defer { self.importURL = nil }
            do {
                let preview = try await playlists.previewImport(file: importURL)
                try Task.checkCancellation()
                browser.dialog = .importM3U8(preview)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { importError = error.localizedDescription }
            }
        }
        .alert("sidebar.import_playlist", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("common.ok", role: .cancel) { importError = nil }
        } message: {
            Text(verbatim: importError ?? "")
        }
        .task(id: FilterRequest(items: browser.items, query: browser.query, locale: locale)) {
            guard let items = browser.items else { return }
            let result = await PlaylistBrowserFilter.apply(items, query: browser.query, locale: locale)
            if !Task.isCancelled { rows = result }
        }
        .task {
            for await change in await playlists.changes() {
                switch change {
                case .tracks(let id), .rules(let id): membershipRevisions[id, default: 0] += 1
                case .playlists: break
                }
            }
        }
        .task {
            for await _ in await library.favoriteChanges() { favoritesRevision += 1 }
        }
        .task {
            for await snapshot in await library.updates() where !snapshot.busy {
                revision = snapshot.revision
            }
        }
        .onAppear {
            artwork.totalCostLimit = 16 * 1024 * 1024
            artwork.countLimit = 64
        }
        .onDisappear { presenter.closeImmediately() }
    }

    private func grid(_ rows: [Playlist]) -> some View {
        let configuration = GridConfiguration(theme: palette.theme, accent: palette.accent, locale: locale,
                                              reduceMotion: reduceMotion, libraryRevision: revision,
                                              favoritesRevision: favoritesRevision, membership: membershipRevisions,
                                              favoritesPinned: favoritesPinned)
        return VirtualGrid(artworkItems: rows, configuration: configuration) { cell, playlist in
            cell.configure(playlist: playlist, palette: palette, locale: locale, library: library,
                           playlists: playlists, cache: artwork, reduceMotion: reduceMotion,
                           preview: .init(playlist: playlist, libraryRevision: revision,
                                          favoritesRevision: favoritesRevision,
                                          membershipRevision: membershipRevisions[playlist.id, default: 0]),
                           open: { destination = .playlist(playlist.id) },
                           play: { player.playPlaylist(playlist.id, playlists: playlists) },
                           context: { openMenu(playlist, at: $0) })
        }
    }

    private func openMenu(_ playlist: Playlist, at point: CGPoint) {
        let items = playlistMenuItems(playlist, player: player, playlists: playlists, browser: browser,
                                      favoritesPinned: $favoritesPinned, locale: locale)
        presenter.present(at: point, reduceMotion: reduceMotion) { [weak presenter] in
            LiquidGlassContextMenuItems(items: items, close: { presenter?.close() })
                .environment(\.themePalette, palette)
                .environment(\.locale, locale)
                .preferredColorScheme(palette.theme.colorScheme)
        }
    }

    private struct GridConfiguration: Equatable {
        let theme: AppTheme
        let accent: Color
        let locale: Locale
        let reduceMotion: Bool
        let libraryRevision: Int?
        let favoritesRevision: Int
        let membership: [String: Int]
        let favoritesPinned: Bool
    }

    private struct FilterRequest: Equatable {
        let items: [Playlist]?
        let query: String
        let locale: Locale
    }
}

func playlistMenuItems(_ playlist: Playlist, player: PlaybackModel, playlists: PlaylistService,
                       browser: PlaylistBrowserModel, favoritesPinned: Binding<Bool>,
                       locale: Locale) -> [LiquidGlassContextMenu.Item] {
    let id = playlist.id
    let pinned = playlist.isFavorites ? favoritesPinned.wrappedValue : playlist.pinnedAt != nil
    var items: [LiquidGlassContextMenu.Item] = [
        .init(title: "player.play", icon: "play") { player.playPlaylist(id, playlists: playlists) },
        .init(title: "player.shuffle", icon: "shuffle") { player.playPlaylist(id, playlists: playlists, shuffled: true) },
        .init(title: "context_menu.play_next", icon: "text.line.first.and.arrowtriangle.forward") {
            player.enqueuePlaylist(id, playlists: playlists, next: true)
        },
        .init(title: "context_menu.add_to_queue", icon: "text.badge.plus") {
            player.enqueuePlaylist(id, playlists: playlists, next: false)
        },
        .init(title: pinned ? "context_menu.unpin_from_sidebar" : "context_menu.pin_to_sidebar",
              icon: pinned ? "pin.slash" : "pin", dividerBefore: true) {
            if playlist.isFavorites { favoritesPinned.wrappedValue.toggle() }
            else { player.togglePlaylistPin(id, playlists: playlists) }
        },
    ]
    if !playlist.isFavorites {
        items.append(.init(title: "sidebar.rename", icon: "pencil") { browser.dialog = .rename(playlist) })
        if playlist.isSmart {
            items.append(.init(title: "context_menu.edit_rules", icon: "sparkles") { browser.dialog = .editSmart(playlist) })
        }
        items.append(.init(title: "context_menu.export_playlist", icon: "arrow.down.to.line", isEnabled: browser.canExport) {
            browser.chooseExport(for: playlist, locale: locale)
        })
        items.append(.init(title: "sidebar.delete", icon: "trash", role: .destructive) { browser.playlistToDelete = playlist })
    }
    return items
}

nonisolated enum PlaylistBrowserFilter {
    @concurrent static func apply(_ playlists: [Playlist], query: String, locale: Locale) async -> [Playlist] {
        let needle = SearchPolicy.fold(query)
        return playlists.filter {
            !Task.isCancelled && (needle.isEmpty || SearchPolicy.fold($0.displayName(locale: locale)).contains(needle))
        }
            .sorted {
                if $0.isFavorites != $1.isFavorites { return $0.isFavorites }
                let order = $0.name.compare($1.name, locale: locale)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }
}

nonisolated extension Playlist {
    func displayName(locale: Locale) -> String {
        if isFavorites { return String(localized: LocalizedStringResource("sidebar.favorites", locale: locale)) }
        return name.isEmpty ? String(localized: LocalizedStringResource("library.playlist", locale: locale)) : name
    }

    var symbol: String { isFavorites ? "star" : (isSmart ? "sparkles" : "music.note.list") }
}

/// Only fallback covers depend on membership or the library. Favorite changes
/// invalidate Favorites and live rules that reference favorite status.
nonisolated struct PlaylistCoverRequest: Equatable, Sendable {
    let id: String
    let customKey: String?
    let libraryRevision: Int?
    let favoritesRevision: Int
    let membershipRevision: Int

    init(playlist: Playlist, libraryRevision: Int?, favoritesRevision: Int, membershipRevision: Int) {
        id = playlist.id
        customKey = playlist.artworkKey.flatMap { $0.isEmpty ? nil : $0 }
        self.libraryRevision = customKey == nil ? libraryRevision : nil
        let dependsOnFavorites = playlist.isFavorites || playlist.smartConfig?.dependsOnFavorites == true
        self.favoritesRevision = customKey == nil && dependsOnFavorites ? favoritesRevision : 0
        self.membershipRevision = customKey == nil ? membershipRevision : 0
    }

    func keys(playlists: PlaylistService) async throws -> [String] {
        if let customKey { return [customKey] }
        let tracks = try await playlists.previewTracks(id: id, limit: 4)
        try Task.checkCancellation()
        return Self.fallbackKeys(in: tracks)
    }

    static func fallbackKeys(in tracks: [Track]) -> [String] {
        var keys: [String] = []
        for track in tracks.prefix(4) {
            let key = track.artworkKey
            if !key.isEmpty, !keys.contains(key) { keys.append(key) }
        }
        return keys.count == 4 ? keys : Array(keys.prefix(1))
    }
}
