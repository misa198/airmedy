import Foundation

struct LibraryDetailTrack: Identifiable, Sendable {
    let id: String
    let title: String
    let artists: String
    var number = 0
    var duration = 0
    var lyricsArtist = ""
    var artworkURL: URL? = nil
    var links = LibraryTrackLinks()

    func displayNumber(at index: Int) -> Int { number > 0 ? number : index + 1 }

    static func totalDuration(_ tracks: [Self]) -> Int {
        tracks.reduce(0) { total, track in
            total + min(max(0, track.duration), Int.max - total)
        }
    }
}

struct LibraryTrackLinks: Sendable {
    var albumID: String?
    var artists: [LibraryTrackArtist] = []
}

struct LibraryTrackArtist: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

enum LibraryTrackDestination: Hashable {
    case album(String)
    case artist(LibraryTrackArtist)
}
