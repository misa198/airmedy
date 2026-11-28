import Foundation

nonisolated struct Track: Sendable, Equatable, Identifiable {
    var id = ""
    var path = ""
    var title = ""
    var sortTitle = ""
    var albumID: String?
    var albumTitle = ""
    var albumSortTitle = ""
    var dateAdded: Date?
    var playCount = 0
    var releaseDate = ""
    var originalDate = ""
    var albumReleaseDate = ""
    var albumOriginalDate = ""
    var trackNumber = 0
    var totalTracks = 0
    var discNumber = 0
    var totalDiscs = 0
    var duration = 0
    var bitrate = 0
    var sampleRate = 0
    var bitDepth = 0
    var format = ""
    var codec = ""
    var artworkKey = ""
    var rawArtistNames = ""
    var artists: [ArtistReference] = []
    var rawAlbumArtistNames = ""
    var albumArtists: [ArtistReference] = []
    var rawGenreNames = ""
    var genres: [Genre] = []
    var rawComposerNames = ""
    var composers: [Composer] = []
    var copyright = ""
    var bpm = 0
    var label = ""
    var isrc = ""
    var otherMetadata = "{}"
    var fileSize: Int64 = 0
    var mtime: Int64 = 0
    var isFavorite = false
}

nonisolated struct ArtistReference: Sendable, Equatable, Identifiable {
    var id: String
    var name: String
}

nonisolated struct Artist: Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var normalizationKey: String
    var sortName: String
}

nonisolated struct Genre: Sendable, Equatable {
    var id: String
    var name: String
    var normalizationKey: String
}

nonisolated struct Composer: Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var normalizationKey: String
}

nonisolated struct Album: Sendable, Equatable, Identifiable {
    var id = ""
    var title = ""
    var sortTitle = ""
    var normalizationKey = ""
    var releaseDate = ""
    var originalDate = ""
    var copyright = ""
    var artworkKey = ""
    var artists: [Artist] = []
    var dateAdded: Date?
}

nonisolated struct MetadataRead: Sendable {
    var track: Track
    var album: Album
    var artwork: Data?
    var lyrics = ""
}

nonisolated struct TrackImport: Sendable {
    var track: Track
    var album: Album
    var artists: [Artist]
    var albumArtists: [Artist]
    var genres: [Genre]
    var composers: [Composer]
    var lyrics: String
}

nonisolated struct WatchedFolder: Sendable, Equatable, Identifiable {
    let id: String
    let path: String
}

nonisolated struct LibrarySettings: Sendable, Equatable, Codable {
    static let defaultDelimiters = [";", "\\\\", ","]
    var interval = "1h"
    var artists = defaultDelimiters
    var albumArtists = defaultDelimiters
    var genres = defaultDelimiters
    var composers = defaultDelimiters

    var period: Duration? {
        switch interval {
        case "15s": .seconds(15)
        case "15m": .seconds(900)
        case "30m": .seconds(1800)
        case "1h": .seconds(3600)
        default: nil
        }
    }

    func validate() throws {
        guard ["manual", "launch", "15s", "15m", "30m", "1h"].contains(interval) else {
            throw LibraryError.invalidSettings
        }
        for list in [artists, albumArtists, genres, composers] {
            var seen = Set<String>()
            for delimiter in list {
                let value = delimiter.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, value.unicodeScalars.count <= 5, seen.insert(value).inserted else {
                    throw LibraryError.invalidSettings
                }
            }
        }
    }

    var signature: String {
        // JSON of ordered lists, just like desktop; interval does not affect splitting.
        String(decoding: try! JSONEncoder().encode([artists, albumArtists, genres, composers]), as: UTF8.self)
    }
}

nonisolated enum LibraryError: Error, Sendable, Equatable {
    case busy, duplicateFolder, coveredFolder, invalidSettings, invalidMetadata, unavailableFolder, storageClosed, missingTrack
}

nonisolated enum LibraryPolicy {
    static func fold(_ value: String) -> String {
        let scalars = value.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
            $0.properties.generalCategory != .nonspacingMark
        }
        return String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
    }

    static func normalizationKey(_ value: String) -> String {
        fold(value.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " "))
    }

    static func sort(_ value: String) -> String {
        var result = value.replacingOccurrences(of: #"^(the|a|an)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        result = fold(result)
        result = String(result.drop(while: { $0.unicodeScalars.allSatisfy {
            CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        }}))
        let regex = try! NSRegularExpression(pattern: "[0-9]+")
        for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            let range = Range(match.range, in: result)!
            let number = String(result[range])
            result.replaceSubrange(range, with: String(repeating: "0", count: max(0, 4 - number.count)) + number)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func split(_ value: String, delimiters: [String]) -> [String] {
        var parts = [value]
        for delimiter in delimiters {
            let delimiter = delimiter.trimmingCharacters(in: .whitespacesAndNewlines)
            if !delimiter.isEmpty { parts = parts.flatMap { $0.components(separatedBy: delimiter) } }
        }
        var seen = Set<String>()
        return parts.compactMap {
            let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && seen.insert(name.lowercased()).inserted ? name : nil
        }
    }

    static func contains(root: String, path: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    static func build(_ metadata: MetadataRead, settings: LibrarySettings,
                      identity: @Sendable (String) -> String) throws -> TrackImport {
        guard metadata.track.path.hasPrefix("/"), !metadata.track.path.contains("\0") else {
            throw LibraryError.invalidMetadata
        }
        func entities(_ raw: String, _ delimiters: [String]) -> [Artist] {
            var seen = Set<String>()
            return split(raw, delimiters: ["; "] + delimiters).compactMap { name in
                let key = normalizationKey(name)
                // Distinct spellings can resolve to the same domain identity.
                guard seen.insert(key).inserted else { return nil }
                return Artist(id: identity(key), name: name, normalizationKey: key, sortName: sort(name))
            }
        }
        var track = metadata.track
        track.id = identity(track.path)
        let artists = entities(track.rawArtistNames, settings.artists)
        let albumArtists = entities(track.rawAlbumArtistNames, settings.albumArtists)
        var album = metadata.album
        if !album.title.isEmpty {
            album.normalizationKey = normalizationKey(album.title) + "|" + (albumArtists.first?.id ?? artists.first?.id ?? "")
            album.id = identity(album.normalizationKey)
            track.albumID = album.id
        } else { track.albumID = nil }
        return TrackImport(track: track, album: album, artists: artists, albumArtists: albumArtists,
                           genres: entities(track.rawGenreNames, settings.genres).map { Genre(id: $0.id, name: $0.name, normalizationKey: $0.normalizationKey) },
                           composers: entities(track.rawComposerNames, settings.composers).map { Composer(id: $0.id, name: $0.name, normalizationKey: $0.normalizationKey) },
                           lyrics: metadata.lyrics)
    }
}

nonisolated protocol MetadataExtractor: Sendable {
    func extract(_ file: ScanFile) async throws -> MetadataRead
}

/// Resized artwork variants kept beside each original (desktop `sm` / `md`).
nonisolated enum ArtworkSize: String, Sendable, CaseIterable {
    case small = "sm"
    case medium = "md"
}

nonisolated protocol ArtworkCache: Sendable {
    func original(for key: String) async throws -> Data?
    func save(_ data: Data) async throws -> String
    func artwork(for key: String, size: ArtworkSize) async throws -> Data?
    func cleanup(activeKeys: @Sendable () async throws -> Set<String>) async throws
}

nonisolated protocol LibraryIdentity: Sendable {
    func id(_ seed: String) -> String
}

nonisolated extension ArtworkCache {
    func original(for key: String) async throws -> Data? { nil }
}
