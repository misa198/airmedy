import OSLog
import SwiftUI

struct LibraryEntitiesView: View {
    let kind: LibraryEntityKind

    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @AppStorage private var sort: LibraryEntitySort
    @AppStorage private var ascending: Bool
    @State private var query = ""
    @State private var source: Source?
    @State private var results: LibraryEntityResults?
    @State private var loadFailed = false
    @State private var playlistEntity: LibraryEntity?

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
        .sheet(item: $playlistEntity) { entity in
            LibraryPlaylistPicker(trackIDs: entity.trackIDs)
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
        NavigationLink {
            LibraryTracksView(entityKind: kind, entityID: entity.id, entityName: entity.name)
        } label: {
            LibraryEntityRow(name: entity.name, artworkURL: entity.artworkURL,
                             artworkPlaceholder: kind == .artists ? kind.symbol : nil)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let playback {
                Button("track_context_play_next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    playback.playNext(entity.trackIDs)
                }
                let queued = Set(playback.snapshot.queue.trackIDs)
                if entity.trackIDs.contains(where: { !queued.contains($0) }) {
                    Button("track_context_add_to_queue", systemImage: "text.append") {
                        playback.append(entity.trackIDs)
                    }
                }
            }
            if syncModel != nil {
                Button("track_context_add_to_playlist", systemImage: "text.badge.plus") {
                    playlistEntity = entity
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
                LocalArtworkImage(url: artworkURL, maxPixelSize: 144) {
                    Circle()
                        .fill(colors.glass)
                        .overlay { Circle().strokeBorder(colors.borderGlass) }
                        .overlay {
                            Image(systemName: artworkPlaceholder)
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(colors.textMuted)
                        }
                }
                .frame(width: 48, height: 48)
                .clipShape(.circle)
                .accessibilityHidden(true)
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

#Preview {
    VStack(spacing: 0) {
        LibraryEntityRow(name: "Alan Walker", artworkURL: nil, artworkPlaceholder: "person")
        Divider()
        LibraryEntityRow(name: "Anne-Marie", artworkURL: nil, artworkPlaceholder: "person")
    }
    .padding(.horizontal, 20)
    .airmedyTheme(.system)
}
