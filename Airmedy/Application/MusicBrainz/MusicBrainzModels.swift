import Foundation

nonisolated enum MusicBrainzMatch<Value: Sendable>: Sendable {
    case matched(Value)
    case candidates([Value])
    case notFound
}

nonisolated enum MusicBrainzError: LocalizedError, Equatable {
    case insufficientMetadata
    case invalidResponse
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .insufficientMetadata: "MusicBrainz lookup needs more metadata"
        case .invalidResponse: "MusicBrainz returned an invalid response"
        case .httpStatus(let status): "MusicBrainz returned HTTP \(status)"
        }
    }
}

nonisolated struct MusicBrainzRecordingQuery: Sendable {
    var recordingID: UUID?
    var artistID: UUID?
    var isrc = ""
    var title = ""
    var artistNames: [String] = []
    var albumTitle = ""
    var durationSeconds: Int?

    init(recordingID: UUID? = nil, artistID: UUID? = nil, isrc: String = "", title: String = "",
         artistNames: [String] = [], albumTitle: String = "", durationSeconds: Int? = nil) {
        self.recordingID = recordingID
        self.artistID = artistID
        self.isrc = isrc
        self.title = title
        self.artistNames = artistNames
        self.albumTitle = albumTitle
        self.durationSeconds = durationSeconds
    }

    init(track: Track, recordingID: UUID? = nil, artistID: UUID? = nil) {
        self.init(recordingID: recordingID, artistID: artistID, isrc: track.isrc, title: track.title,
                  artistNames: track.artists.isEmpty ? [track.rawArtistNames] : track.artists.map(\.name),
                  albumTitle: track.albumTitle, durationSeconds: track.duration)
    }
}

nonisolated struct MusicBrainzArtistQuery: Sendable {
    var artistID: UUID?
    var name = ""
}

nonisolated struct MusicBrainzArtist: Decodable, Sendable, Identifiable {
    struct Name: Decodable, Sendable {
        let name: String
    }

    struct Relation: Decodable, Sendable {
        struct Link: Decodable, Sendable {
            let resource: String
        }

        let type: String
        let url: Link?
    }

    let id: UUID
    let name: String
    let aliases: [Name]?
    let disambiguation: String?
    let area: Name?
    let type: String?
    let score: Int?
    let relations: [Relation]?

    var wikidataID: String? {
        for relation in relations ?? [] where relation.type == "wikidata" {
            guard let resource = relation.url?.resource,
                  let parts = URLComponents(string: resource),
                  let host = parts.host?.lowercased(), host == "wikidata.org" || host == "www.wikidata.org",
                  let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  let match = parts.percentEncodedPath.wholeMatch(of: #/\/wiki\/(Q[0-9]+)/#) else { continue }
            return String(match.1)
        }
        return nil
    }
}

nonisolated struct MusicBrainzRecording: Decodable, Sendable, Identifiable {
    struct ArtistCredit: Decodable, Sendable {
        let artist: MusicBrainzArtist
        let name: String
        let joinPhrase: String

        enum CodingKeys: String, CodingKey {
            case artist, name
            case joinPhrase = "joinphrase"
        }
    }

    struct Release: Decodable, Sendable, Identifiable {
        let id: UUID
        let title: String
    }

    let id: UUID
    let title: String
    let length: Int?
    let disambiguation: String?
    let artistCredit: [ArtistCredit]?
    let releases: [Release]?
    let score: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, length, disambiguation, releases, score
        case artistCredit = "artist-credit"
    }
}
