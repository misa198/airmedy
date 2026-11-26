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
    @FocusState private var searchFocused: Bool
    @State private var loading = true
    @State private var error: String?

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
                } else if filteredItems.isEmpty {
                    EmptyPlaceholder(systemImage: kind.symbol, message: "library.no_results")
                        .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(filteredItems) { item in
                                Button {
                                    searchFocused = false
                                    select(item.id, item.name)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: kind.symbol)
                                            .font(.system(size: 14))
                                            .frame(width: 32, height: 32)
                                            .background(palette.text.opacity(0.06), in: Circle())
                                        Text(item.name)
                                            .font(.system(size: 14, weight: .regular))
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        if hoveredID == item.id {
                                            Image(systemName: "play.circle.fill")
                                                .font(.system(size: 22))
                                                .foregroundStyle(palette.text)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(height: 48)
                                    .background(selectedID == item.id ? palette.text.opacity(0.08) : .clear,
                                                in: RoundedRectangle(cornerRadius: 10))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .onHover { hovering in
                                    hoveredID = hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
                                }
                                .accessibilityIdentifier("library.entity.\(item.id)")
                                .accessibilityAddTraits(selectedID == item.id ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .scrollClipDisabled()
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .simultaneousGesture(TapGesture().onEnded { searchFocused = false })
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
        .task {
            await reload()
            guard let library else { return }
            for await state in await library.updates() {
                if Task.isCancelled { break }
                if state.phase == .complete && !state.busy { await reload() }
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
