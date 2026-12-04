import Foundation

enum LibraryEntityKind: String, Sendable {
    case artists, composers, genres

    var title: LocalizedStringResource {
        switch self {
        case .artists: "library_artists"
        case .composers: "library_composers"
        case .genres: "library_genres"
        }
    }

    var emptyTitle: LocalizedStringResource {
        switch self {
        case .artists: "artists_empty_title"
        case .composers: "composers_empty_title"
        case .genres: "genres_empty_title"
        }
    }

    var symbol: String {
        switch self {
        case .artists: "person"
        case .composers: "pencil.and.outline"
        case .genres: "guitars"
        }
    }

    var metadataPath: String { "$.\(rawValue)" }
}

struct LibraryEntity: Identifiable, Sendable {
    let id: String
    let name: String
    var sortName: String?
    var dateAdded: String?
    var artworkURL: URL?
    var trackIDs: [String] = []

    var nameForSorting: String { sortName ?? name }
}

struct LibraryEntityDetails: Sendable {
    let entity: LibraryEntity
    let albums: [LibraryAlbum]
    let trackIDs: [String]

    @concurrent static func make(entity: LibraryEntity, albums: [LibraryAlbum]) async throws -> Self {
        let members = Set(entity.trackIDs)
        let results = try await LibraryAlbumResults.make(from: albums, query: "", sort: .name, ascending: true)
        return Self(entity: entity, albums: results.albums, trackIDs: results.trackIDs.filter { members.contains($0) })
    }
}

enum LibraryEntitySort: String, CaseIterable, Sendable {
    case name, dateAdded

    var title: LocalizedStringResource {
        switch self {
        case .name: "sort_name"
        case .dateAdded: "sort_date_added"
        }
    }
}

struct LibraryEntityResults: Sendable {
    let rows: [LibraryEntity]
    let indexEntries: [LibraryIndexEntry]

    @concurrent static func make(from entities: [LibraryEntity], query: String, sort: LibraryEntitySort,
                                ascending: Bool) async throws -> Self {
        let query = LibraryText.normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let matches = try entities.filter {
            try Task.checkCancellation()
            return query.isEmpty || LibraryText.normalized($0.name).contains(query)
        }
        let order: SortOrder = ascending ? .forward : .reverse
        let name = KeyPathComparator<LibraryEntity>(\.name, order: order)
        let id = KeyPathComparator<LibraryEntity>(\.id, order: order)
        if sort == .dateAdded {
            let date = KeyPathComparator<LibraryEntity>(\.dateAdded, order: order)
            let rows = matches.sorted(using: [date, name, id])
            try Task.checkCancellation()
            return Self(rows: rows, indexEntries: [])
        }

        let grouped = Dictionary(grouping: matches) { LibraryText.indexLabel($0.nameForSorting) }
        let labels = grouped.keys.filter { $0 != "#" }.sorted() + (grouped["#"] == nil ? [] : ["#"])
        let sortName = KeyPathComparator<LibraryEntity>(\.nameForSorting, order: order)
        var rows: [LibraryEntity] = []
        var indexEntries: [LibraryIndexEntry] = []
        for label in ascending ? labels : Array(labels.reversed()) {
            try Task.checkCancellation()
            let group = grouped[label, default: []].sorted(using: [sortName, name, id])
            if let first = group.first {
                indexEntries.append(LibraryIndexEntry(label: label, targetID: first.id))
                rows.append(contentsOf: group)
            }
        }
        return Self(rows: rows, indexEntries: indexEntries)
    }
}
