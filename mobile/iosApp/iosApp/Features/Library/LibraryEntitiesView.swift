import OSLog
import SwiftUI

struct LibraryEntitiesView: View {
    let kind: LibraryEntityKind

    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @AppStorage private var sort: LibraryEntitySort
    @AppStorage private var ascending: Bool
    @State private var query = ""
    @State private var source: Source?
    @State private var results: LibraryEntityResults?
    @State private var loadFailed = false
    @State private var selectedEntityID: String?
    @State private var playlistSelection: LibraryEntityPlaylistSelection?

    init(kind: LibraryEntityKind) {
        self.kind = kind
        _sort = AppStorage(wrappedValue: .name, "library.\(kind.rawValue).sort")
        _ascending = AppStorage(wrappedValue: true, "library.\(kind.rawValue).ascending")
    }

    var body: some View {
        let revision = syncModel?.libraryRevision ?? 0
        let request = Request(sourceID: source?.id, query: query, sort: sort, ascending: ascending)

        LibraryBrowseView(query: $query, indexEntries: results?.indexEntries ?? []) {
            if results?.rows.isEmpty != false {
                LibraryBrowseStatus(query: query, isLoaded: results != nil, loadFailed: loadFailed,
                                    emptyTitle: kind.emptyTitle, errorTitle: "library_entities_load_error",
                                    symbol: kind.symbol)
            }
        } rows: {
            ForEach(results?.rows ?? []) { entity in
                entityLink(entity)
                    .padding(.horizontal, 4)
                    .overlay(alignment: .bottom) {
                        if entity.id != results?.rows.last?.id { Divider().padding(.horizontal, 4) }
                    }
                    .id(entity.id)
                    .accessibilityIdentifier("library.\(kind.rawValue).\(entity.id)")
            }
        }
        .navigationTitle(Text(kind.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                LibrarySortMenu(sort: $sort, ascending: $ascending, options: LibraryEntitySort.allCases,
                                optionTitle: { $0.title }) { EmptyView() }
            }
        }
        .navigationDestination(item: $selectedEntityID) { id in
            LibraryEntityDetailView(kind: kind, entityID: id)
        }
        .sheet(item: $playlistSelection) { selection in
            LibraryPlaylistPicker(trackIDs: selection.trackIDs, mode: .entityAdd)
        }
        .accessibilityIdentifier("screen.library.\(kind.rawValue)")
        .task(id: revision) {
            if source?.revision != revision {
                source = nil
                results = nil
            }
            loadFailed = false
            do {
                let entities = try await syncModel?.libraryEntities(kind) ?? []
                try Task.checkCancellation()
                source = Source(revision: revision, entities: entities)
            } catch {
                guard !Task.isCancelled else { return }
                loadFailed = true
                Log.sync.error("Unable to load library entities: \(String(describing: error))")
            }
        }
        .task(id: request) {
            guard let source else { return }
            do {
                let prepared = try await LibraryEntityResults.make(from: source.entities, query: request.query,
                                                                   sort: request.sort, ascending: request.ascending)
                try Task.checkCancellation()
                results = prepared
            } catch is CancellationError {
                return
            } catch {
                loadFailed = true
                Log.sync.error("Unable to prepare library entities: \(String(describing: error))")
            }
        }
    }

    private func entityLink(_ entity: LibraryEntity) -> some View {
        LibraryEntityMenu(addToPlaylist: { playlistSelection = LibraryEntityPlaylistSelection(trackIDs: $0) }) { items in
            LibraryContextMenu(deferredItems: {
                let revision = syncModel?.libraryRevision
                do {
                    let details = try await syncModel?.libraryEntityDetails(kind: kind, id: entity.id)
                    guard !Task.isCancelled, revision == syncModel?.libraryRevision, let details else { return [] }
                    return items(details.trackIDs)
                } catch {
                    if !Task.isCancelled {
                        Log.sync.error("Unable to load library entity menu: \(String(describing: error))")
                    }
                    return []
                }
            }) {
                Button {
                    selectedEntityID = entity.id
                } label: {
                    LibraryEntityRow(name: entity.name, artworkURL: entity.artworkURL,
                                     artworkPlaceholder: kind == .artists ? kind.symbol : nil)
                }
                .buttonStyle(.plain)
            } preview: {
                DiscCardMenuPreview(title: Text(entity.name)) {
                    if kind == .artists {
                        LibraryArtistArtwork(url: entity.artworkURL, size: 88, symbol: kind.symbol, symbolSize: 32)
                    } else {
                        ArtworkCard(url: nil, cornerRadius: 16, placeholderSize: 32, placeholderSymbol: kind.symbol)
                    }
                }
            }
        }
    }

    private struct Source {
        let id = UUID()
        let revision: Int
        let entities: [LibraryEntity]
    }

    private struct Request: Equatable {
        let sourceID: UUID?
        let query: String
        let sort: LibraryEntitySort
        let ascending: Bool
    }
}

private struct LibraryEntityRow: View {
    @Environment(\.airmedyColors) private var colors

    let name: String
    let artworkURL: URL?
    let artworkPlaceholder: String?

    var body: some View {
        HStack(spacing: 12) {
            if let artworkPlaceholder {
                LibraryArtistArtwork(url: artworkURL, size: 48, symbol: artworkPlaceholder, symbolSize: 20)
            }

            Text(name)
                .font(.body.weight(.semibold))
                .foregroundStyle(colors.textMain)
                .lineLimit(2)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(colors.textMuted)
                .padding(.trailing, 6)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 48)
        .padding(.vertical, 6)
        .contentShape(.rect)
    }
}

struct LibraryArtistArtwork: View {
    @Environment(\.airmedyColors) private var colors

    let url: URL?
    let size: CGFloat
    let symbol: String
    let symbolSize: CGFloat

    var body: some View {
        LocalArtworkImage(url: url, maxPixelSize: Int(size * 3)) {
            Circle()
                .fill(colors.glass)
                .overlay { Circle().strokeBorder(colors.borderGlass) }
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: symbolSize, weight: .medium))
                        .foregroundStyle(colors.textMuted)
                }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }
}

struct LibraryEntityMenu<Content: View>: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(\.locale) private var locale

    let addToPlaylist: ([String]) -> Void
    @ViewBuilder let content: (@escaping ([String]) -> [LibraryMenuItem]) -> Content

    var body: some View { content(items) }

    private func items(for trackIDs: [String]) -> [LibraryMenuItem] {
        guard !trackIDs.isEmpty else { return [] }
        var items: [LibraryMenuItem] = []
        if let playback {
            let queued = Set(playback.snapshot.queue.trackIDs)
            items += LibraryQueueActions.items(playback: playback, trackIDs: trackIDs,
                                               showAddToQueue: trackIDs.contains { !queued.contains($0) }, locale: locale)
        }
        if syncModel != nil {
            items.append(.action("track_context_add_to_playlist", "text.badge.plus", locale: locale) {
                addToPlaylist(trackIDs)
            })
        }
        return items
    }
}

struct LibraryEntityPlaylistSelection: Identifiable {
    let id = UUID()
    let trackIDs: [String]
}

#Preview {
    VStack(spacing: 0) {
        LibraryEntityRow(name: "Alan Walker", artworkURL: nil, artworkPlaceholder: "person")
        Divider()
        LibraryEntityRow(name: "Anne-Marie", artworkURL: nil, artworkPlaceholder: "person")
    }
    .padding(.horizontal, 20)
    .airmedyTheme(.system)
}
