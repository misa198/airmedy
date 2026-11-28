import Foundation

nonisolated struct MetadataUpdate: Sendable, Equatable {
    var title = ""
    var artist = ""
    var albumArtist = ""
    var albumTitle = ""
    var genre = ""
    var composer = ""
    var releaseDate = ""
    var originalDate = ""
    var trackNumber = 0
    var totalTracks = 0
    var discNumber = 0
    var totalDiscs = 0
    var bpm = 0
    var label = ""
    var isrc = ""
    var lyrics = ""
    /// nil preserves all existing pictures; a value replaces embedded pictures.
    var artwork: Data?

    init() {}

    init(_ metadata: MetadataRead) {
        let track = metadata.track
        title = track.title
        artist = track.rawArtistNames
        albumArtist = track.rawAlbumArtistNames
        albumTitle = metadata.album.title
        genre = track.rawGenreNames
        composer = track.rawComposerNames
        releaseDate = track.releaseDate
        originalDate = track.originalDate
        trackNumber = track.trackNumber
        totalTracks = track.totalTracks
        discNumber = track.discNumber
        totalDiscs = track.totalDiscs
        bpm = track.bpm
        label = track.label
        isrc = track.isrc
        lyrics = metadata.lyrics
    }

    func validate() throws {
        for value in [releaseDate, originalDate] where !value.isEmpty {
            guard PartialMetadataDate.parse(value) == value,
                  value.wholeMatch(of: #/[0-9]{4}(?:-[0-9]{2}(?:-[0-9]{2})?)?/#) != nil else {
                throw MetadataEditError.invalidDate
            }
        }
        guard [trackNumber, totalTracks, discNumber, totalDiscs, bpm].allSatisfy({ $0 >= 0 }) else {
            throw MetadataEditError.invalidNumber
        }
        guard ![title, artist, albumArtist, albumTitle, genre, composer, label, isrc, lyrics].contains(where: { $0.contains("\0") }) else {
            throw LibraryError.invalidMetadata
        }
    }
}

nonisolated enum MetadataEditError: Error, Sendable, Equatable {
    case invalidDate, invalidNumber, invalidArtwork, unsupportedWrite, fileChanged
}

nonisolated protocol MetadataWriter: Sendable {
    func read(path: String) async throws -> MetadataRead
    func write(path: String, fields: MetadataUpdate) async throws
}

nonisolated enum PartialMetadataDate {
    static func parse(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let date = value.prefix { $0 != "T" && $0 != " " }
        guard let match = date.wholeMatch(of: #/([0-9]{4})(?:-([0-9]{2})(?:-([0-9]{2}))?)?/#),
              let year = Int(match.1), year > 0 else { return nil }
        let month = match.2.flatMap { Int($0) }
        let day = match.3.flatMap { Int($0) }
        let time = value[date.endIndex...]
        let clock = #/[T ][0-9]{2}(?::[0-9]{2}(?::[0-9]{2}(?:\.[0-9]+)?)?)?(?:Z|[+-][0-9]{2}:?[0-9]{2})?/#
        guard time.isEmpty || (day != nil && time.wholeMatch(of: clock) != nil) else { return nil }
        let components = DateComponents(timeZone: .gmt, year: year, month: month ?? 1, day: day ?? 1)
        guard components.isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
        return String(date)
    }
}

nonisolated protocol MetadataArtworkFiles: Sendable {
    func read(_ url: URL) async throws -> Data
    func export(_ data: Data, to url: URL) async throws
}
