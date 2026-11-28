import Foundation

nonisolated struct GroupedAlbumTracks: Sendable {
    struct Group: Sendable {
        let album: Album?
        let tracks: [Track]
        let trackIDs: [String]
        let duration: Int
    }

    enum Row: Identifiable, Equatable, Sendable {
        case album(Album?, group: Int)
        case track(Track, group: Int, index: Int)

        enum ID: Hashable, Sendable {
            case album(String?)
            case track(String)
        }

        var id: ID {
            switch self {
            case .album(let album, _): .album(album?.id)
            case .track(let track, _, _): .track(track.id)
            }
        }

        var isAlbum: Bool {
            if case .album = self { return true }
            return false
        }
    }

    let groups: [Group]
    let rows: [Row]
    let trackIDs: [String]
    let duration: Int

    @concurrent static func prepare(tracks: [Track], albums: [Album], locale: Locale) async throws -> Self {
        let byID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
        let grouped = try Dictionary(grouping: tracks) { track in
            try Task.checkCancellation()
            return track.albumID
        }
        let keys = grouped.keys.sorted { a, b in
            // Keep the albumless section after named albums, including those without a year.
            guard let a else { return false }
            guard let b else { return true }
            let albumA = byID[a], albumB = byID[b]
            let yearA = albumA?.releaseYear ?? 0, yearB = albumB?.releaseYear ?? 0
            if yearA != yearB { return yearA > yearB }
            let comparison = (albumA?.title ?? "").compare(albumB?.title ?? "", locale: locale)
            return comparison == .orderedSame ? a < b : comparison == .orderedAscending
        }

        var groups: [Group] = []
        var rows: [Row] = []
        var trackIDs: [String] = []
        rows.reserveCapacity(tracks.count + keys.count)
        trackIDs.reserveCapacity(tracks.count)
        for key in keys {
            let ordered = try grouped[key, default: []].sorted { a, b in
                try Task.checkCancellation()
                let discA = max(1, a.discNumber), discB = max(1, b.discNumber)
                if discA != discB { return discA < discB }
                if a.trackNumber != b.trackNumber { return a.trackNumber < b.trackNumber }
                let yearA = a.releaseYear, yearB = b.releaseYear
                if yearA != yearB { return yearA > yearB }
                if a.sortTitle != b.sortTitle { return a.sortTitle < b.sortTitle }
                return a.id < b.id
            }
            let album = key.map { byID[$0] ?? Album(id: $0, title: ordered.first?.albumTitle ?? "") }
            let ids = ordered.map(\.id)
            let group = groups.count
            let duration = ordered.reduce(0) { $0 + $1.duration }
            groups.append(Group(album: album, tracks: ordered, trackIDs: ids, duration: duration))
            rows.append(.album(album, group: group))
            for (index, track) in ordered.enumerated() {
                rows.append(.track(track, group: group, index: index))
            }
            trackIDs.append(contentsOf: ids)
        }
        try Task.checkCancellation()
        return Self(groups: groups, rows: rows, trackIDs: trackIDs, duration: groups.reduce(0) { $0 + $1.duration })
    }
}
