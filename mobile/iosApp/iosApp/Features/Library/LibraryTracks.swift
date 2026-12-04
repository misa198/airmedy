import Foundation

struct LibraryTrack: Identifiable, Sendable {
    let id: String
    let title: String
    let artists: String
    let artworkURL: URL?
    let sortTitle: String
    let sortArtists: String
    let duration: Int
    let album: String
    let year: String
    let releaseDate: String
    let originalDate: String
    let playCount: Int
    let discNumber: Int
    let trackNumber: Int
    let albumArtist: String
    let composer: String
    let dateAdded: String
    let lyricsArtist: String
    let links: LibraryTrackLinks
    var searchMetadata: [String] = []

    var detailTrack: LibraryDetailTrack {
        LibraryDetailTrack(id: id, title: title, artists: artists, duration: duration,
                           lyricsArtist: lyricsArtist, artworkURL: artworkURL, links: links)
    }
}

enum LibraryTrackSort: String, CaseIterable, Sendable {
    case name, artist, duration, album, year, releaseDate, originalDate, playCount
    case discNumber, trackNumber, albumArtist, composer, dateAdded

    var title: LocalizedStringResource {
        switch self {
        case .name: "sort_name"
        case .artist: "sort_artist"
        case .duration: "track_info_duration"
        case .album: "sort_album"
        case .year: "track_info_year"
        case .releaseDate: "sort_release_date"
        case .originalDate: "sort_original_date"
        case .playCount: "sort_play_count"
        case .discNumber: "sort_disc_number"
        case .trackNumber: "sort_track_number"
        case .albumArtist: "sort_album_artist"
        case .composer: "track_info_composer"
        case .dateAdded: "sort_date_added"
        }
    }

    fileprivate func comparator(order: SortOrder) -> KeyPathComparator<LibraryTrack> {
        switch self {
        case .name: KeyPathComparator(\.sortTitle, order: order)
        case .artist: KeyPathComparator(\.sortArtists, order: order)
        case .duration: KeyPathComparator(\.duration, order: order)
        case .album: KeyPathComparator(\.album, order: order)
        case .year: KeyPathComparator(\.year, order: order)
        case .releaseDate: KeyPathComparator(\.releaseDate, order: order)
        case .originalDate: KeyPathComparator(\.originalDate, order: order)
        case .playCount: KeyPathComparator(\.playCount, order: order)
        case .discNumber: KeyPathComparator(\.discNumber, order: order)
        case .trackNumber: KeyPathComparator(\.trackNumber, order: order)
        case .albumArtist: KeyPathComparator(\.albumArtist, order: order)
        case .composer: KeyPathComparator(\.composer, order: order)
        case .dateAdded: KeyPathComparator(\.dateAdded, order: order)
        }
    }
}

struct LibraryTrackResults: Sendable {
    struct Section: Identifiable, Sendable {
        let label: String?
        let tracks: [LibraryTrack]
        var id: String? { label }
    }

    let sections: [Section]
    let trackIDs: [String]

    @concurrent static func make(from tracks: [LibraryTrack], query: String, sort: LibraryTrackSort,
                                ascending: Bool) async throws -> Self {
        let query = LibraryText.normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let matches = try tracks.filter {
            try Task.checkCancellation()
            return query.isEmpty || LibraryText.normalized($0.title).contains(query) || LibraryText.normalized($0.artists).contains(query)
        }
        let order: SortOrder = ascending ? .forward : .reverse
        let tieBreak = sort == .name ? LibraryTrackSort.artist : .name
        let comparators = [sort.comparator(order: order), tieBreak.comparator(order: order), KeyPathComparator(\.id, order: order)]
        let sorted = matches.sorted(using: comparators)
        try Task.checkCancellation()

        let sections: [Section]
        if sort == .name || sort == .artist {
            let groups = Dictionary(grouping: sorted) { track in
                let name = sort == .name ? track.sortTitle : track.sortArtists
                return LibraryText.indexLabel(name)
            }
            let labels = groups.keys.filter { $0 != "#" }.sorted() + (groups["#"] == nil ? [] : ["#"])
            sections = (ascending ? labels : Array(labels.reversed())).map { Section(label: $0, tracks: groups[$0, default: []]) }
        } else {
            sections = sorted.isEmpty ? [] : [Section(label: nil, tracks: sorted)]
        }
        return Self(sections: sections, trackIDs: sections.flatMap { $0.tracks.map(\.id) })
    }
}
