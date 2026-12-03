import OSLog
import SwiftUI

struct LibraryTracksView: View {
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @AppStorage("library.tracks.sort") private var sort = LibraryTrackSort.name
    @AppStorage("library.tracks.ascending") private var ascending = true
    @State private var query = ""
    @State private var source: Source?
    @State private var results: LibraryTrackResults?
    @State private var loadFailed = false
    @State private var menu = LibraryTrackMenuState()

    var entityKind: LibraryEntityKind = .artists
    var entityID: String?
    var entityName: String?

    var body: some View {
        let revision = syncModel?.libraryRevision ?? 0
        let request = Request(sourceID: source?.id, query: query, sort: sort, ascending: ascending)

        LibraryBrowseView(query: $query, trackIDs: results?.trackIDs ?? [], indexEntries: indexEntries) {
            LibraryBrowseStatus(query: query, isLoaded: results != nil, loadFailed: loadFailed,
                                emptyTitle: "tracks_empty_title", errorTitle: "library_tracks_load_error",
                                symbol: "music.note")
        } rows: {
            if let results {
                ForEach(results.sections) { section in
                    ForEach(section.tracks) { track in
                        LibraryTrackMenuRow(track: track.detailTrack, menu: $menu) {
                            guard let index = results.trackIDs.firstIndex(of: track.id) else { return }
                            playback?.play(results.trackIDs, startIndex: index)
                        } rowLabel: {
                            LibraryArtworkRowLabel(title: track.title, subtitle: track.artists, artworkURL: track.artworkURL)
                        }
                        .id(track.id)
                        .padding(.trailing, section.label == nil ? 0 : 4)
                        .padding(.vertical, 5)
                        .overlay(alignment: .bottom) { Divider().padding(.leading, 56) }
                    }
                }
            }
        }
        .navigationTitle(entityName.map { Text($0) } ?? Text("library_tracks"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                LibrarySortMenu(sort: $sort, ascending: $ascending, options: LibraryTrackSort.allCases,
                                optionTitle: { $0.title }) { EmptyView() }
            }
        }
        .accessibilityIdentifier("screen.library.tracks")
        .modifier(LibraryTrackMenuPresentation(menu: $menu))
        .task(id: revision) {
            if source?.revision != revision {
                source = nil
                results = nil
            }
            loadFailed = false
            do {
                let tracks = try await syncModel?.libraryTracks(kind: entityKind, entityID: entityID) ?? []
                try Task.checkCancellation()
                source = Source(revision: revision, tracks: tracks)
            } catch {
                guard !Task.isCancelled else { return }
                loadFailed = true
                Log.sync.error("Unable to load tracks: \(String(describing: error))")
            }
        }
        .task(id: request) {
            guard let source else { return }
            do {
                let result = try await LibraryTrackResults.make(from: source.tracks, query: request.query,
                                                                sort: request.sort, ascending: request.ascending)
                try Task.checkCancellation()
                results = result
            } catch is CancellationError {
                return
            } catch {
                Log.sync.error("Unable to prepare tracks: \(String(describing: error))")
            }
        }
    }

    private var indexEntries: [LibraryIndexEntry] {
        results?.sections.compactMap { section in
            guard let label = section.label, let first = section.tracks.first else { return nil }
            return LibraryIndexEntry(label: label, targetID: first.id)
        } ?? []
    }

    private struct Source {
        let id = UUID()
        let revision: Int
        let tracks: [LibraryTrack]
    }

    private struct Request: Equatable {
        let sourceID: UUID?
        let query: String
        let sort: LibraryTrackSort
        let ascending: Bool
    }
}
