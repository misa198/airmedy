import Foundation

nonisolated struct ArtistArtworkPlugin: Identifiable, Sendable {
    enum Status: String, Sendable { case ready, missing, invalid }

    let id: String
    var name: String
    var version: String?
    var homepage: String? = nil
    var bundled = false
    var enabled = true
    var status: Status = .invalid
    var error: String?
}

nonisolated struct ArtistArtworkProviderPreference: Codable, Sendable {
    let id: String
    var enabled = true
}

nonisolated struct ArtistArtworkQuery: Sendable {
    var artistName: String?
    var musicBrainzArtistID: UUID?
    var disambiguation: String?
    var wikidataID: String?
}

nonisolated struct ArtistArtworkCandidate: Equatable, Sendable {
    let artistName: String
    let externalID: String
    let imageURL: URL
    let sourceURL: URL
    var musicBrainzArtistID: UUID?
    var disambiguation: String?
}

nonisolated struct ArtistArtworkPluginError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
