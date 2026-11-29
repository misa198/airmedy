import AppKit
import SwiftUI

struct AlbumsView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("albums.viewMode") private var mode = Mode.grid
    @AppStorage("albums.compact") private var compact = false
    @AppStorage("albums.sortColumn") private var sort = AlbumColumn.title
    @AppStorage("albums.sortDescending") private var descending = false
    @AppStorage("albums.showArtist") private var showArtist = true
    @AppStorage("albums.showYear") private var showYear = true
    @AppStorage("albums.showDateAdded") private var showDateAdded = false
    @AppStorage("albums.columnWidths") private var columnWidths = Data()
    @FocusState private var searchFocused: Bool
    @State private var listOffset: CGFloat = 0
    @State private var query = ""
    @State private var albums: [Album]?
    @State private var rows: [Album]?
    @State private var revision = 0
    @State private var retry = 0
    @State private var error: String?
    @State private var presenter = LiquidGlassContextMenuPresenter()
    @State private var newPlaylistAlbum: Album?
    @State private var artwork: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 64
        return cache
    }()

    let library: LibraryService
    let player: PlaybackModel
    let playlists: PlaylistService?
    @Binding var destination: SidebarDestination
    let active: Bool
    let gridScrollPosition: LibraryScrollPosition<Album.ID>
    let listScrollPosition: LibraryScrollPosition<Album.ID>

    private enum Mode: String { case grid, list }

    private var columns: [AlbumColumn] {
        [.title] + (showArtist ? [.artist] : []) + (showYear ? [.year] : []) + (showDateAdded ? [.dateAdded] : [])
    }

    var body: some View {
        let filter = AlbumFilter(query: query, column: sort, descending: descending, locale: locale)
        LibraryPageLayout(title: Text("library.albums"), separatorOpacity: 0.6) {
            LibraryFilterMenu(accessibilityID: "albums.options", items: filterItems)
            LiquidGlassInput(placeholder: "library.search_albums", text: $query, kind: .search,
                             focus: $searchFocused, fieldIdentifier: "albums.search")
                .frame(width: 220)
        } content: {
            if let rows {
                if rows.isEmpty {
                    EmptyPlaceholder(systemImage: "opticaldisc", message: "library.no_albums")
                } else if mode == .grid {
                    grid(rows)
                } else {
                    list(rows)
                }
            } else if let error {
                VStack(spacing: 12) {
                    Text(verbatim: error).foregroundStyle(palette.muted)
                    Button("storage.retry") { retry += 1 }
                }
                .padding()
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .task(id: retry) { await observeLibrary() }
        .task(id: FilterRequest(revision: revision, filter: filter)) {
            guard let albums else { return }
            if revision > 0, !query.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            let result = await filter.apply(to: albums)
            if !Task.isCancelled { rows = result }
        }
        .onChange(of: active) { _, active in
            if !active {
                searchFocused = false
                presenter.closeImmediately()
            }
        }
        .onDisappear { presenter.closeImmediately() }
        .sheet(item: $newPlaylistAlbum) { album in
            if let playlists {
                CreateAlbumPlaylistSheet(albumID: album.id, player: player, playlists: playlists)
                    .environment(\.locale, locale)
            }
        }
    }

    private var filterItems: [LiquidGlassContextMenu.Item] {
        var items: [LiquidGlassContextMenu.Item] = [
            .init(title: "library.layout", icon: "rectangle.split.2x1", submenu: [
                .init(title: "library.grid_view", icon: "square.grid.2x2", isSelected: mode == .grid) { mode = .grid },
                .init(title: "library.list_view", icon: "list.bullet", isSelected: mode == .list) { mode = .list },
            ]),
            .init(title: "track_table.sort", icon: "arrow.up.arrow.down", submenu: AlbumColumn.allCases.map { column in
                let selected = sort == column
                return .init(title: column.label, icon: "arrow.up.arrow.down", isSelected: selected,
                             trailingIcon: selected ? (descending ? "arrow.down" : "arrow.up") : nil,
                             action: { selectSort(column) })
            }),
            .init(title: "track_table.columns", icon: "tablecells", isEnabled: mode == .list, submenu: [
                columnItem(.artist, visible: $showArtist),
                columnItem(.year, visible: $showYear),
                columnItem(.dateAdded, visible: $showDateAdded),
            ]),
        ]
        if mode == .list { items.append(LibraryFilterMenu.compactItem($compact)) }
        return items
    }

    private func columnItem(_ column: AlbumColumn, visible: Binding<Bool>) -> LiquidGlassContextMenu.Item {
        .init(title: column.label, icon: "tablecells", isSelected: visible.wrappedValue) {
            visible.wrappedValue.toggle()
        }
    }

    private func grid(_ rows: [Album]) -> some View {
        VirtualGrid(artworkItems: rows,
                    configuration: CellConfiguration(palette: palette, locale: locale, reduceMotion: reduceMotion),
                    scrollPosition: active ? gridScrollPosition : nil) { cell, album in
            cell.configure(album: album, palette: palette, locale: locale, library: library,
                           artwork: artwork, reduceMotion: reduceMotion, open: { destination = $0 },
                           play: { player.playAlbum(album.id) }, context: { openMenu(album, at: $0) })
        }
    }

    private var preferredWidths: AlbumColumnWidths {
        (try? JSONDecoder().decode(AlbumColumnWidths.self, from: columnWidths)) ?? AlbumColumnWidths()
    }

    private func list(_ rows: [Album]) -> some View {
        GeometryReader { geometry in
            let viewport = geometry.size.width
            let layout = AlbumListLayout(width: viewport, columns: columns, preferred: preferredWidths)
            let overflow = max(0, layout.contentWidth - viewport)
            let rowHeight = compact ? LibraryTableStyle.compactRowHeight : LibraryTableStyle.rowHeight
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    listHeader(layout)

                    VirtualTable(items: rows, width: layout.contentWidth, rowHeight: rowHeight,
                                 appearance: NSAppearance(named: palette.theme == .light ? .aqua : .darkAqua),
                                 configuration: CellConfiguration(palette: palette, locale: locale, reduceMotion: reduceMotion),
                                 verticalIndicatorTrailingInset: max(0, overflow - listOffset),
                                 selectionBackground: LibraryTableStyle.selection(palette),
                                 alternatingRowBackground: LibraryTableStyle.alternating(palette),
                                 primaryAction: { destination = .album($0.id, $0.displayTitle(locale: locale)) },
                                 showTransientContextMenu: { album, point, onDismiss in
                                     openMenu(album, at: point, onDismiss: onDismiss)
                                 },
                                 activatesOnClick: true, selectsOnClick: false,
                                 scrollPosition: active ? listScrollPosition : nil,
                                 makeCell: { _ in AlbumListCell() }, layoutCell: { $0.columns = layout }) { cell, album, index in
                        cell.configure(album, index: index, compact: compact, palette: palette, locale: locale, library: library,
                                       cache: artwork, open: { destination = $0 }, play: { player.playAlbum(album.id) })
                    }
                }
                .frame(width: layout.contentWidth, height: geometry.size.height)
            }
            .scrollIndicators(overflow > 0.5 ? .automatic : .never, axes: .horizontal)
            .onScrollGeometryChange(for: CGFloat.self, of: { geometry in
                min(overflow, max(0, geometry.contentOffset.x + geometry.contentInsets.leading))
            }) { _, offset in listOffset = offset }
            .onAppear { listOffset = 0 }
        }
    }

    private func listHeader(_ layout: AlbumListLayout) -> some View {
        HStack(spacing: 0) {
            Text("#")
                .foregroundStyle(palette.muted)
                .frame(width: layout.numberWidth)
                .overlay(alignment: .trailing) {
                    LibraryTableResizeHandle(width: layout.numberWidth, minimum: LibraryTableStyle.numberWidth) { width in
                        var preferred = preferredWidths
                        preferred.number = width
                        saveWidths(preferred)
                    }
                }
            ForEach(layout.columns) { column in
                let width = layout.width(for: column)
                LibraryTableSortButton(title: column.label, selected: sort == column,
                                       descending: descending) { selectSort(column) }
                    .foregroundStyle(sort == column ? palette.accent : palette.muted)
                    .padding(.leading, LibraryTableStyle.cellInset)
                    .padding(.trailing, 14)
                    .frame(width: width, height: LibraryTableStyle.headerHeight, alignment: .leading)
                    .clipped()
                    .help(Text(column.label))
                    .overlay(alignment: .trailing) {
                        LibraryTableResizeHandle(width: width, minimum: column.minimumWidth) { width in
                            var preferred = preferredWidths
                            preferred.columns[column] = width
                            saveWidths(preferred)
                        }
                    }
            }
            Spacer(minLength: 0)
        }
        .libraryTableHeader(palette)
    }

    private func saveWidths(_ widths: AlbumColumnWidths) {
        if let data = try? JSONEncoder().encode(widths) { columnWidths = data }
    }

    private func selectSort(_ column: AlbumColumn) {
        descending = sort == column ? !descending : false
        sort = column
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
                let result = try await library.allAlbums()
                try Task.checkCancellation()
                albums = result
                revision += 1
                error = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if rows == nil { self.error = LibrarySettingsModel.message(error) }
                else { player.errorMessage = LibrarySettingsModel.message(error) }
            }
        }
    }

    private func openMenu(_ album: Album, at point: CGPoint, onDismiss: (() -> Void)? = nil) {
        presenter.present(at: point, reduceMotion: reduceMotion, onDismiss: onDismiss) {
            AlbumContextMenu(album: album, player: player, playlists: playlists,
                             createPlaylist: { newPlaylistAlbum = album },
                             close: { [weak presenter] in presenter?.close() })
                .environment(\.themePalette, palette)
                .environment(\.locale, locale)
                .preferredColorScheme(palette.theme.colorScheme)
        }
    }

    private struct FilterRequest: Equatable {
        let revision: Int
        let filter: AlbumFilter
    }

    private struct CellConfiguration: Equatable {
        let theme: AppTheme
        let accent: Color
        let locale: Locale
        let reduceMotion: Bool

        init(palette: ThemePalette, locale: Locale, reduceMotion: Bool) {
            theme = palette.theme
            accent = palette.accent
            self.locale = locale
            self.reduceMotion = reduceMotion
        }
    }
}

nonisolated enum AlbumColumn: String, Sendable, Identifiable, CaseIterable, Codable {
    case title, artist, year, dateAdded

    var id: Self { self }

    var minimumWidth: CGFloat {
        switch self {
        case .title: 180
        case .artist: 140
        case .year: 70
        case .dateAdded: 100
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .title: "track_table.title"
        case .artist: "track_table.artist"
        case .year: "track_table.year"
        case .dateAdded: "track_table.dateAdded"
        }
    }
}

nonisolated struct AlbumFilter: Equatable, Sendable {
    let query: String
    let column: AlbumColumn
    let descending: Bool
    let locale: Locale

    @concurrent func apply(to albums: [Album]) async -> [Album] {
        let needle = SearchPolicy.fold(query)
        let matches = albums.filter { album in
            !Task.isCancelled && (needle.isEmpty || SearchPolicy.fold(album.title).contains(needle)
                || album.artists.contains { SearchPolicy.fold($0.name).contains(needle) })
        }
        return matches.sorted { lhs, rhs in
            let titleOrder = (lhs.sortTitle.isEmpty ? lhs.title : lhs.sortTitle)
                .compare(rhs.sortTitle.isEmpty ? rhs.title : rhs.sortTitle, locale: locale)
            let order: ComparisonResult = switch column {
            case .title: titleOrder
            case .artist: artistSortName(lhs).compare(artistSortName(rhs), locale: locale)
            case .year: compare(lhs.releaseYear, rhs.releaseYear)
            case .dateAdded: compare(lhs.dateAdded ?? .distantPast, rhs.dateAdded ?? .distantPast)
            }
            if order != .orderedSame { return order == (descending ? .orderedDescending : .orderedAscending) }
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private func artistSortName(_ album: Album) -> String {
        guard let artist = album.artists.first else { return "" }
        return artist.sortName.isEmpty ? artist.name : artist.sortName
    }

    private func compare<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }
}

extension Album {
    var artistNames: String { artists.map(\.name).joined(separator: ", ") }

    func displayTitle(locale: Locale) -> String {
        title.isEmpty ? String(localized: "library.unknown_album", locale: locale) : title
    }
}

extension NSView {
    func openAlbumArtists(_ artists: [Artist], open: @escaping (SidebarDestination) -> Void) {
        if let artist = artists.first, artists.count == 1 {
            open(.artist(artist.id, artist.name))
        } else {
            let menu = NSMenu()
            for artist in artists {
                menu.addItem(NativeMenuItem(artist.name) { open(.artist(artist.id, artist.name)) })
            }
            menu.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.maxY), in: self)
        }
    }
}
