import Foundation

nonisolated struct MusicBrainzRequest: Sendable {
    enum Entity: String, Sendable { case artist, recording }

    enum Response: Sendable {
        case missing
        case artists([MusicBrainzArtist])
        case recordings([MusicBrainzRecording], total: Int)

        var isEmpty: Bool {
            switch self {
            case .missing: true
            case .artists(let items): items.isEmpty
            case .recordings(let items, _): items.isEmpty
            }
        }
    }

    let entity: Entity
    let isLookup: Bool
    let url: URL

    var key: String { url.path() + "?" + (url.query(percentEncoded: true) ?? "") }

    static func lookup(_ entity: Entity, id: UUID, includes: String? = nil) throws -> Self {
        let includes = includes ?? (entity == .artist ? "aliases" : "artist-credits")
        return try Self(entity, id: id, parameters: [URLQueryItem(name: "inc", value: includes)])
    }

    static func search(_ entity: Entity, query: String, limit: Int = 25) throws -> Self {
        try Self(entity, id: nil, parameters: [URLQueryItem(name: "limit", value: String(limit)),
                                               URLQueryItem(name: "query", value: query)])
    }

    static func quoted(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }

    static func artistArtworkSearch(name: String) throws -> Self {
        let special: Set<Character> = ["+", "-", "&", "|", "!", "(", ")", "{", "}", "[", "]",
                                       "^", "\"", "~", "*", "?", ":", "\\", "/"]
        let escaped = name.map { special.contains($0) ? "\\" + String($0) : String($0) }.joined()
        return try search(.artist, query: "artist:\"\(escaped)\"", limit: 5)
    }

    private init(_ entity: Entity, id: UUID?, parameters: [URLQueryItem]) throws {
        self.entity = entity
        isLookup = id != nil
        var components = URLComponents()
        components.scheme = "https"
        components.host = "musicbrainz.org"
        components.path = "/ws/2/" + entity.rawValue
        if let id { components.path += "/" + id.uuidString.lowercased() }
        components.queryItems = (parameters + [URLQueryItem(name: "fmt", value: "json")]).sorted { $0.name < $1.name }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw MusicBrainzError.insufficientMetadata }
        self.url = url
    }

    func decode(_ data: Data, cached: Bool = false) throws -> Response {
        if cached, isLookup, data == Self.missingPayload { return .missing }
        let decoder = JSONDecoder()
        switch (entity, isLookup) {
        case (.artist, true):
            return .artists([try decoder.decode(MusicBrainzArtist.self, from: data)])
        case (.recording, true):
            return .recordings([try decoder.decode(MusicBrainzRecording.self, from: data)], total: 1)
        case (.artist, false):
            let search = try decoder.decode(ArtistSearch.self, from: data)
            try Self.validate(count: search.count, returned: search.artists.count)
            return .artists(search.artists)
        case (.recording, false):
            let search = try decoder.decode(RecordingSearch.self, from: data)
            try Self.validate(count: search.count, returned: search.recordings.count)
            return .recordings(search.recordings, total: search.count)
        }
    }

    static let missingPayload = Data("null".utf8)

    private static func validate(count: Int, returned: Int) throws {
        guard count >= returned, (count == 0) == (returned == 0) else { throw MusicBrainzError.invalidResponse }
    }

    private struct ArtistSearch: Decodable {
        let count: Int
        let artists: [MusicBrainzArtist]
    }

    private struct RecordingSearch: Decodable {
        let count: Int
        let recordings: [MusicBrainzRecording]
    }
}
