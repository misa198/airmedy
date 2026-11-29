import SwiftUI

enum LibraryEntityKind {
    case artists, genres, composers

    var sidebar: SidebarDestination {
        switch self {
        case .artists: .artists
        case .genres: .genres
        case .composers: .composers
        }
    }

    var symbol: String {
        switch self {
        case .artists: "person"
        case .genres: "tag"
        case .composers: SidebarDestination.composers.symbol
        }
    }

    var detailIdentifier: String {
        switch self {
        case .artists: "artistDetail"
        case .genres: "genreDetail"
        case .composers: "composerDetail"
        }
    }

    var fallbackTitle: Text {
        self == .artists ? Text("library.unknown_artist") : sidebar.title
    }

    func destination(id: String, name: String) -> SidebarDestination {
        switch self {
        case .artists: .artist(id, name)
        case .genres: .genre(id, name)
        case .composers: .composer(id, name)
        }
    }
}

struct EntityExplorerView<Detail: View>: View {
    private struct Item: Identifiable {
        let id: String
        let name: String
    }

    @Environment(\.themePalette) private var palette
    let kind: LibraryEntityKind
    let library: LibraryService?
    let selectedID: String?
    let select: (String, String) -> Void
    @ViewBuilder var detail: () -> Detail
    @State private var items: [Item] = []
    @State private var query = ""
    @State private var hoveredID: String?
    @State private var clickedID: String?
    @State private var pendingScrollID: String?
    @FocusState private var searchFocused: Bool
    @State private var loading = true
    @State private var error: String?
    @State private var artworkRevision = 0

    private var filteredItems: [Item] {
        guard !query.isEmpty else { return items }
        let needle = LibraryPolicy.normalizationKey(query)
        return items.filter { LibraryPolicy.normalizationKey($0.name).contains(needle) }
    }

    private var searchPlaceholder: String {
        switch kind {
        case .artists: "library.search_artists"
        case .genres: "library.search_genres"
        case .composers: "library.search_composers"
        }
    }

    var body: some View {
        let rows = filteredItems
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if loading && items.isEmpty {
                    Spacer()
                    ProgressView()
                    Spacer()
                } else if let error, items.isEmpty {
                    Spacer()
                    Text(error).foregroundStyle(palette.muted).padding()
                    Button("storage.retry") { Task { await reload() } }
                    Spacer()
                } else if rows.isEmpty {
                    EmptyPlaceholder(systemImage: kind.symbol, message: "library.no_results")
                        .frame(maxHeight: .infinity)
                } else {
                    list(rows)
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    kind.sidebar.title
                        .font(.system(size: 24, weight: .bold))
                        .onTapGesture { searchFocused = false }
                        .accessibilityIdentifier("library.entityTitle")
                    LiquidGlassInput(placeholder: searchPlaceholder, text: $query, kind: .search,
                                     focus: $searchFocused, fieldIdentifier: "library.entitySearch")
                }
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .padding(.bottom, 16)
            }
            .frame(width: 252)
            .background(palette.background)
            .clipped()

            palette.separator.frame(width: 1)

            Group {
                if selectedID != nil {
                    detail()
                } else {
                    EmptyPlaceholder(systemImage: kind.symbol, message: "library.select_item")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { searchFocused = false }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
        }
        .onChange(of: selectedID, initial: true) { _, id in
            pendingScrollID = id == clickedID ? nil : id
            clickedID = nil
        }
        .onChange(of: pendingScrollID.flatMap { id in items.contains { $0.id == id } ? id : nil }) { _, id in
            if let id, !rows.contains(where: { $0.id == id }) {
                query = ""
            }
        }
        .task {
            await reload()
            guard let library else { return }
            for await state in await library.updates() {
                if Task.isCancelled { break }
                if state.phase == .complete && !state.busy {
                    if kind == .artists { artworkRevision = state.revision }
                    await reload()
                }
            }
        }
    }

    private func list(_ rows: [Item]) -> some View {
        let scrollID = pendingScrollID.flatMap { id in rows.contains { $0.id == id } ? id : nil }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(rows) { item in
                        EntityExplorerRow(id: item.id, name: item.name, symbol: kind.symbol,
                                          selected: selectedID == item.id, hovered: hoveredID == item.id,
                                          library: kind == .artists ? library : nil,
                                          artworkRevision: artworkRevision) {
                            searchFocused = false
                            pendingScrollID = nil
                            clickedID = selectedID == item.id ? nil : item.id
                            select(item.id, item.name)
                        }
                        .onHover { hovering in
                            hoveredID = hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollClipDisabled()
            .scrollEdgeEffectStyle(.soft, for: .top)
            .simultaneousGesture(TapGesture().onEnded { searchFocused = false })
            .onChange(of: scrollID, initial: true) { _, id in
                guard let id, id == pendingScrollID, id == selectedID else { return }
                proxy.scrollTo(id, anchor: .center)
                pendingScrollID = nil
            }
        }
    }

    private func reload() async {
        guard let library else { loading = false; return }
        loading = items.isEmpty
        do {
            let loaded: [Item]
            switch kind {
            case .artists: loaded = try await library.allArtists().map { Item(id: $0.id, name: $0.name) }
            case .genres: loaded = try await library.allGenres().map { Item(id: $0.id, name: $0.name) }
            case .composers: loaded = try await library.allComposers().map { Item(id: $0.id, name: $0.name) }
            }
            guard !Task.isCancelled else { return }
            items = loaded
            error = nil
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        loading = false
    }
}

private struct EntityExplorerRow: View {
    @Environment(\.themePalette) private var palette
    @State private var visible = false
    @State private var artwork: CGImage?

    let id: String
    let name: String
    let symbol: String
    let selected: Bool
    let hovered: Bool
    let library: LibraryService?
    let artworkRevision: Int
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Group {
                    if let artwork {
                        Image(decorative: artwork, scale: 1).resizable().scaledToFill()
                    } else {
                        Image(systemName: symbol).font(.system(size: 14))
                    }
                }
                .frame(width: 32, height: 32)
                .background(palette.text.opacity(0.06))
                .clipShape(Circle())
                .accessibilityHidden(true)
                Text(name)
                    .font(.system(size: 14, weight: .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if hovered {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(palette.text)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            .background(selected ? palette.text.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.entity.\(id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onScrollVisibilityChange(threshold: 0.01) { if library != nil { visible = $0 } }
        .task(id: visible ? artworkRevision : nil) {
            guard visible, let library, let updates = await library.artistArtworkUpdates(id: id) else { return }
            for await _ in updates {
                let key = await library.storedArtistArtworkKey(id: id)
                guard !Task.isCancelled else { return }
                var image: CGImage?
                if let key, let data = try? await library.artwork(for: key, size: .small) {
                    image = await LibraryCellArtwork.decode(data)
                }
                guard !Task.isCancelled else { return }
                artwork = image
            }
        }
    }
}
