import Foundation

nonisolated enum TrackColumn: String, CaseIterable, Codable {
    case number, title, artist, duration, album, year, releaseDate, originalDate, genre, favorite
    case playCount, discNumber, trackNumber, albumArtist, composer, dateAdded, actions, listenedTime

    static let defaults: Set<Self> = [.artist, .duration, .album, .year, .favorite]
    static let libraryColumns = allCases.filter { $0 != .listenedTime }

    var required: Bool { self == .number || self == .title || self == .actions }
    var sortable: Bool { ![.number, .actions, .genre, .favorite, .listenedTime].contains(self) }
    var flexible: Bool { [.title, .artist, .album, .genre, .albumArtist, .composer].contains(self) }

    var minimum: CGFloat {
        switch self {
        case .number, .actions: 48
        case .title: 180
        case .artist, .album, .albumArtist, .composer: 140
        case .duration, .listenedTime: 96
        case .year: 70
        case .releaseDate, .originalDate: 150
        case .genre: 120
        case .favorite: 52
        case .playCount: 72
        case .discNumber: 80
        case .trackNumber: 88
        case .dateAdded: 100
        }
    }

    func compare(_ a: Track, _ b: Track, locale: Locale) -> ComparisonResult {
        func string(_ a: String, _ b: String) -> ComparisonResult { a.compare(b, locale: locale) }
        func value<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
            a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending
        }
        switch self {
        case .title: return string(a.sortTitle.isEmpty ? a.tableTitle : a.sortTitle, b.sortTitle.isEmpty ? b.tableTitle : b.sortTitle)
        case .artist: return string(a.rawArtistNames, b.rawArtistNames)
        case .album: return string(a.albumSortTitle.isEmpty ? a.albumTitle : a.albumSortTitle,
                                  b.albumSortTitle.isEmpty ? b.albumTitle : b.albumSortTitle)
        case .duration: return value(a.duration, b.duration)
        case .playCount: return value(a.playCount, b.playCount)
        case .discNumber: return value(a.discNumber, b.discNumber)
        case .trackNumber: return value(a.trackNumber, b.trackNumber)
        case .albumArtist: return string(a.rawAlbumArtistNames, b.rawAlbumArtistNames)
        case .composer: return string(a.rawComposerNames, b.rawComposerNames)
        case .dateAdded: return value(a.dateAdded ?? .distantPast, b.dateAdded ?? .distantPast)
        default: return .orderedSame
        }
    }

    fileprivate func dateForSorting(_ track: Track) -> String {
        switch self {
        case .year:
            for date in [track.releaseDate, track.originalDate, track.albumReleaseDate] {
                let year = date.prefix(4)
                if year.count == 4, let value = Int(year), value > 0 { return String(year) }
            }
            return ""
        case .releaseDate:
            return [track.releaseDate, track.originalDate, track.albumReleaseDate]
                .first(where: { !$0.isEmpty }) ?? ""
        case .originalDate:
            return [track.originalDate, track.releaseDate, track.albumOriginalDate, track.albumReleaseDate]
                .first(where: { !$0.isEmpty }) ?? ""
        default: return ""
        }
    }
}

extension Track {
    nonisolated var tableTitle: String { title.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : title }
}

nonisolated struct TrackTableOptions: Codable, Equatable {
    var visible = TrackColumn.defaults
    var order = TrackColumn.libraryColumns
    var widths: [TrackColumn: CGFloat] = [:]
    var sort: TrackColumn?
    var descending = false

    static var analytics: Self {
        Self(visible: [.artist, .listenedTime, .playCount], order: [.title, .artist, .listenedTime, .playCount])
    }

    var columns: [TrackColumn] {
        var seen: Set<TrackColumn> = []
        return (order + TrackColumn.allCases).filter {
            $0 != .number && $0 != .actions && ($0.required || visible.contains($0)) && seen.insert($0).inserted
        }
    }

    func layoutWidths(for viewport: CGFloat) -> [TrackColumn: CGFloat] {
        let columns = columns
        let all = [.number] + columns
        var layout = Dictionary(uniqueKeysWithValues: all.map { column in
            (column, max(column.minimum, widths[column] ?? column.minimum))
        })
        let extra = viewport - all.reduce(CGFloat.zero) { $0 + layout[$1, default: 0] }
        guard extra > 0 else { return layout }

        let flexible = columns.filter { $0.flexible && widths[$0] == nil }
        let fill = flexible.isEmpty ? Array(columns.suffix(1)) : flexible
        for column in fill { layout[column, default: 0] += extra / CGFloat(fill.count) }
        return layout
    }

    mutating func cycle(_ column: TrackColumn) {
        guard column.sortable else { return }
        if sort != column { sort = column; descending = false }
        else if !descending { descending = true }
        else { sort = nil; descending = false }
    }

    @concurrent static func display(_ tracks: [Track], query: String, sort: TrackColumn?, descending: Bool,
                        locale: Locale, includeAlbum: Bool = true) async throws -> [Track] {
        let needle = LibraryPolicy.fold(query.lowercased())
        let filtered = try tracks.filter { track in
            try Task.checkCancellation()
            let fields = includeAlbum ? [track.title, track.rawArtistNames, track.albumTitle] : [track.title, track.rawArtistNames]
            return needle.isEmpty || fields.contains {
                LibraryPolicy.fold($0.lowercased()).contains(needle)
            }
        }
        guard let sort, sort.sortable else { return filtered }
        if sort == .year || sort == .releaseDate || sort == .originalDate {
            let dated = try filtered.map { track in
                try Task.checkCancellation()
                return (track: track, date: sort.dateForSorting(track))
            }
            return try dated.sorted { lhs, rhs in
                try Task.checkCancellation()
                if lhs.date != rhs.date {
                    return descending ? lhs.date > rhs.date : lhs.date < rhs.date
                }
                guard lhs.date.isEmpty else { return false }
                let lhsAdded = lhs.track.dateAdded ?? .distantPast
                let rhsAdded = rhs.track.dateAdded ?? .distantPast
                if lhsAdded != rhsAdded { return lhsAdded > rhsAdded }
                let title = TrackColumn.title.compare(lhs.track, rhs.track, locale: locale)
                return title == .orderedSame ? lhs.track.id < rhs.track.id : title == .orderedAscending
            }.map(\.track)
        }
        return try filtered.sorted {
            try Task.checkCancellation()
            return sort.compare($0, $1, locale: locale) == (descending ? .orderedDescending : .orderedAscending)
        }
    }
}
