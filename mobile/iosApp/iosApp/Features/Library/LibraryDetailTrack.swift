import Foundation

struct LibraryDetailTrack: Identifiable, Sendable {
    let id: String
    let title: String
    let artists: String
    var number = 0
    var duration = 0
    var lyricsArtist = ""
    var artworkURL: URL? = nil

    func displayNumber(at index: Int) -> Int { number > 0 ? number : index + 1 }

    static func totalDuration(_ tracks: [Self]) -> Int {
        tracks.reduce(0) { total, track in
            total + min(max(0, track.duration), Int.max - total)
        }
    }
}
