import Foundation

struct LibraryPlaylist: Identifiable, Sendable {
    static let favoritesID = "favorites"

    let id: String
    let name: String
    let tracks: [LibraryDetailTrack]
    let customArtworkURL: URL?
    var isSmart = false
    var syncFailed = false
    var searchDescription = ""

    var isFavorites: Bool { id == Self.favoritesID }
    var trackIDs: [String] { tracks.map(\.id) }
    var duration: Int { LibraryDetailTrack.totalDuration(tracks) }

    var artworkURLs: [URL] {
        if let customArtworkURL { return [customArtworkURL] }
        var urls: [URL] = []
        for track in tracks {
            guard let url = track.artworkURL, !urls.contains(url) else { continue }
            urls.append(url)
            if urls.count == 4 { break }
        }
        return urls
    }
}
