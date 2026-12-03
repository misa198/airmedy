import OSLog
import SwiftUI

struct LibraryAlbumsView: View {
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @AppStorage("library.albums.sort") private var sort = LibraryAlbumSort.name
    @AppStorage("library.albums.ascending") private var ascending = true
    @AppStorage("library.albums.layout") private var layout = Layout.grid
    @State private var query = ""
    @State private var source: Source?
    @State private var results: LibraryAlbumResults?
    @State private var loadFailed = false
    @State private var selectedID: String?
    @State private var albumMenu = LibraryAlbumMenuState()

    var body: some View {
        let revision = syncModel?.libraryRevision ?? 0
        let request = Request(sourceID: source?.id, query: query, sort: sort, ascending: ascending)
        let columns = layout == .grid ? LibraryAlbumResults.gridColumns : 1
        let index = results?.indexEntries(columns: columns) ?? []

        LibraryBrowseView(query: $query, trackIDs: results?.trackIDs ?? [], indexEntries: index) {
            LibraryBrowseStatus(query: query, isLoaded: results != nil, loadFailed: loadFailed,
                                emptyTitle: "albums_empty_title", errorTitle: "library_albums_load_error",
                                symbol: "opticaldisc")
        } rows: {
            if let results {
                LibraryAlbumRows(results: results, grid: layout == .grid, indexed: !index.isEmpty,
                                 menu: $albumMenu, open: open)
            }
        }
        // Grid and list share album IDs, but the lazy stack must rebuild its rows for a new layout.
        .id(layout)
        .navigationTitle(Text("library_albums"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                LibrarySortMenu(sort: $sort, ascending: $ascending, options: LibraryAlbumSort.allCases,
                                optionTitle: { $0.title }) {
                    Picker("album_display_layout", selection: $layout) {
                        Label("album_display_grid", systemImage: "square.grid.2x2").tag(Layout.grid)
                        Label("album_display_list", systemImage: "list.bullet").tag(Layout.list)
                    }
                    .pickerStyle(.inline)
                }
            }
        }
        .navigationDestination(item: $selectedID) { id in
            LibraryAlbumDetailView(album: source?.albums.first { $0.id == id })
        }
        .accessibilityIdentifier("screen.library.albums")
        .modifier(LibraryAlbumMenuPresentation(state: $albumMenu))
        .task(id: revision) { await loadAlbums(revision: revision) }
        .task(id: request) { await prepareResults(request) }
    }

    private func open(_ album: LibraryAlbum) {
        selectedID = album.id
    }

    private func loadAlbums(revision: Int) async {
        if source?.revision != revision {
            source = nil
            results = nil
        }
        loadFailed = false
        do {
            let albums = try await syncModel?.libraryAlbums() ?? []
            try Task.checkCancellation()
            source = Source(revision: revision, albums: albums)
        } catch {
            guard !Task.isCancelled else { return }
            loadFailed = true
            Log.sync.error("Unable to load albums: \(String(describing: error))")
        }
    }

    private func prepareResults(_ request: Request) async {
        guard let source, source.id == request.sourceID else { return }
        do {
            let result = try await LibraryAlbumResults.make(from: source.albums, query: request.query,
                                                            sort: request.sort, ascending: request.ascending)
            try Task.checkCancellation()
            results = result
        } catch is CancellationError {
            return
        } catch {
            Log.sync.error("Unable to prepare albums: \(String(describing: error))")
        }
    }

    private enum Layout: String { case grid, list }

    private struct Source {
        let id = UUID()
        let revision: Int
        let albums: [LibraryAlbum]
    }

    private struct Request: Equatable {
        let sourceID: UUID?
        let query: String
        let sort: LibraryAlbumSort
        let ascending: Bool
    }
}

private struct LibraryAlbumRows: View {
    let results: LibraryAlbumResults
    let grid: Bool
    let indexed: Bool
    @Binding var menu: LibraryAlbumMenuState
    let open: (LibraryAlbum) -> Void

    var body: some View {
        if grid {
            ForEach(results.gridRows, id: \.first?.id) { row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(row) { album in
                        LibraryAlbumItem(album: album, grid: true, menu: $menu) { open(album) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if row.count < LibraryAlbumResults.gridColumns {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
                .padding(.trailing, indexed ? 8 : 0)
                .padding(.vertical, 6)
                .id(row.first?.id ?? "")
            }
        } else {
            ForEach(results.albums) { album in
                LibraryAlbumItem(album: album, grid: false, menu: $menu) { open(album) }
                    .padding(.trailing, indexed ? 8 : 0)
                    .padding(.vertical, 5)
                    .overlay(alignment: .bottom) { Divider().padding(.leading, 56) }
                    .id(album.id)
            }
        }
    }
}

private struct LibraryAlbumItem: View {
    let album: LibraryAlbum
    let grid: Bool
    @Binding var menu: LibraryAlbumMenuState
    let open: () -> Void

    var body: some View {
        LibraryAlbumMenu(album: album, state: $menu) { items in
            LibraryContextMenu(items: items) {
                Button(action: open) {
                    Group {
                        if grid {
                            DiscCard(title: album.title, subtitle: album.displayArtist, artworkURL: album.artworkURL)
                        } else {
                            LibraryArtworkRowLabel(title: album.title, subtitle: album.displayArtist,
                                                   artworkURL: album.artworkURL)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } preview: {
                DiscCardMenuPreview(title: album.title, subtitle: album.displayArtist, artworkURL: album.artworkURL)
            }
        }
        .accessibilityIdentifier("library.album.\(album.id)")
    }
}

extension LibraryAlbum {
    var displayArtist: String {
        artist.isEmpty ? String(localized: "album_unknown_artist") : artist
    }
}
