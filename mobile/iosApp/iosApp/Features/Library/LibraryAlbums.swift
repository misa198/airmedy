import Foundation

struct LibraryAlbum: Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let sortTitle: String
    let sortArtist: String
    let year: Int
    let dateAdded: String
    let artworkURL: URL?
    let tracks: [LibraryDetailTrack]
    var copyright: String? = nil

    var duration: Int {
        LibraryDetailTrack.totalDuration(tracks)
    }

    static func durationText(_ seconds: Int, locale: Locale) -> String {
        let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(seconds).formatted(.time(pattern: pattern).locale(locale))
    }
}

enum LibraryAlbumSort: String, CaseIterable, Sendable {
    case name, artist, year, dateAdded

    var title: LocalizedStringResource {
        switch self {
        case .name: "sort_name"
        case .artist: "sort_artist"
        case .year: "track_info_year"
        case .dateAdded: "sort_date_added"
        }
    }
}

struct LibraryAlbumResults: Sendable {
    static let gridColumns = 2

    let albums: [LibraryAlbum]
    let trackIDs: [String]
    let gridRows: [ArraySlice<LibraryAlbum>]
    private let indexOffsets: [(label: String, offset: Int)]

    @concurrent static func make(from albums: [LibraryAlbum], query: String, sort: LibraryAlbumSort,
                                ascending: Bool) async throws -> Self {
        let query = LibraryText.normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let matching = try albums.compactMap { album -> SortableAlbum? in
            try Task.checkCancellation()
            guard query.isEmpty || LibraryText.normalized(album.title).contains(query)
                    || LibraryText.normalized(album.artist).contains(query) else { return nil }
            return SortableAlbum(
                album: album, name: AlphabeticalKey(album.sortTitle), artist: AlphabeticalKey(album.sortArtist)
            )
        }
        let order: SortOrder = ascending ? .forward : .reverse
        let primary: KeyPathComparator<SortableAlbum>
        switch sort {
        case .name: primary = KeyPathComparator(\.name, order: order)
        case .artist: primary = KeyPathComparator(\.artist, order: order)
        case .year: primary = KeyPathComparator(\.album.year, order: order)
        case .dateAdded: primary = KeyPathComparator(\.album.dateAdded, order: order)
        }
        let tieBreak = sort == .name
            ? KeyPathComparator(\SortableAlbum.artist, order: order)
            : KeyPathComparator(\SortableAlbum.name, order: order)
        let sorted = matching.sorted(using: [primary, tieBreak, KeyPathComparator(\.album.id, order: order)])
        try Task.checkCancellation()

        var indexOffsets: [(String, Int)] = []
        if sort == .name || sort == .artist {
            for (offset, match) in sorted.enumerated() {
                let label = LibraryText.indexLabel(sort == .name ? match.name.text : match.artist.text)
                if indexOffsets.last?.0 != label {
                    indexOffsets.append((label, offset))
                }
            }
        }

        let albums = sorted.map(\.album)
        let gridRows = stride(from: 0, to: albums.count, by: gridColumns).map { offset in
            albums[offset..<min(offset + gridColumns, albums.count)]
        }
        return Self(albums: albums, trackIDs: albums.flatMap { $0.tracks.map(\.id) },
                    gridRows: gridRows, indexOffsets: indexOffsets)
    }

    func indexEntries(columns: Int) -> [LibraryIndexEntry] {
        indexOffsets.map { label, offset in
            LibraryIndexEntry(label: label, targetID: albums[offset - offset % columns].id)
        }
    }

    private struct SortableAlbum {
        let album: LibraryAlbum
        let name: AlphabeticalKey
        let artist: AlphabeticalKey
    }

    private struct AlphabeticalKey: Comparable {
        let text: String
        let group: Int

        init(_ value: String) {
            text = LibraryText.normalized(value.trimmingCharacters(in: .whitespacesAndNewlines))
            switch text.first ?? " " {
            case "a"..."z": group = 0
            case "0"..."9": group = 1
            default: group = 2
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.group, lhs.text) < (rhs.group, rhs.text)
        }
    }
}
