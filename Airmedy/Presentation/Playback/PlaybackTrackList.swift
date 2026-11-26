import SwiftUI

struct PlaybackTrackList: View {
    @Environment(\.locale) private var locale
    @AppStorage("trackTable.options") private var preference = Data()
    @AppStorage("trackTable.compact") private var compact = false
    @State private var query = ""
    @State private var display: (input: DisplayInput, rows: [Track])?
    @State private var revision: Int?
    @Binding var destination: SidebarDestination
    let model: PlaybackModel
    let library: LibraryService?
    let playlists: PlaylistService?

    private var options: TrackTableOptions {
        (try? JSONDecoder().decode(TrackTableOptions.self, from: preference)) ?? TrackTableOptions()
    }

    var body: some View {
        let options = options
        let input = DisplayInput(tracks: model.library, query: query, sort: options.sort,
                                 descending: options.descending, locale: locale)
        let rows = input.usesLibraryOrder ? input.tracks : displayedRows(for: input)
        LibraryPageLayout(title: Text("sidebar.tracks"), separatorOpacity: 0.6, actions: {
            TrackFilterMenu(options: Binding(get: { self.options }, set: save), compact: $compact)
            LiquidGlassInput(placeholder: "track_table.search", text: $query, kind: .search)
                .frame(width: 220)
        }) {
            if let rows, !rows.isEmpty || !model.loading {
                TrackTable(tracks: rows, model: model, library: library, compact: compact,
                           options: Binding(get: { self.options }, set: save), isQueue: false, playlists: playlists,
                           open: { destination = $0 })
            } else if model.loading || input.tracks != nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            revision = nil
            guard let library else { return }
            for await state in await library.updates() where !state.busy || revision == nil {
                revision = state.revision
            }
        }
        .task(id: revision) {
            if revision != nil || library == nil { await model.refreshTracks() }
        }
        .task(id: input) {
            guard let tracks = input.tracks, !input.usesLibraryOrder else { return }
            if let rows = try? await TrackTableOptions.display(tracks, query: input.query, sort: input.sort,
                                                               descending: input.descending, locale: input.locale),
               !Task.isCancelled { display = (input, rows) }
        }
    }

    private func displayedRows(for input: DisplayInput) -> [Track]? {
        guard let display, !display.rows.isEmpty || display.input == input else { return nil }
        return display.rows
    }

    private func save(_ value: TrackTableOptions) {
        if let data = try? JSONEncoder().encode(value) { preference = data }
    }

    private struct DisplayInput: Equatable {
        let tracks: [Track]?
        let query: String
        let sort: TrackColumn?
        let descending: Bool
        let locale: Locale

        var usesLibraryOrder: Bool { query.isEmpty && sort == nil }
    }
}

private struct TrackFilterMenu: View {
    @Binding var options: TrackTableOptions
    @Binding var compact: Bool

    var body: some View {
        LibraryFilterMenu(accessibilityID: "tracks.options", items: [
            .init(title: "track_table.sort", icon: "arrow.up.arrow.down", submenu: sortItems),
            .init(title: "track_table.columns", icon: "tablecells", submenu: columnItems),
            LibraryFilterMenu.compactItem($compact),
        ])
    }

    private var sortItems: [LiquidGlassContextMenu.Item] {
        TrackColumn.libraryColumns.filter(\.sortable).map { column in
            let selected = options.sort == column
            return .init(title: column.label, icon: "arrow.up.arrow.down", isSelected: selected,
                         trailingIcon: selected ? (options.descending ? "arrow.down" : "arrow.up") : nil,
                         action: { options.cycle(column) })
        }
    }

    private var columnItems: [LiquidGlassContextMenu.Item] {
        TrackColumn.libraryColumns.filter { !$0.required }.map { column in
            .init(title: column.label, icon: "tablecells", isSelected: options.visible.contains(column),
                  action: {
                      if options.visible.contains(column) { options.visible.remove(column) }
                      else { options.visible.insert(column) }
                  })
        }
    }
}
