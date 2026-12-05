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

    /// Manual playlists that can still be edited accept a manual order.
    var canReorder: Bool { !isFavorites && !isSmart && !syncFailed }

    /// The neighbors around `trackID` in an already reordered list, as sent with `MOVE_TRACK`.
    static func moveAnchors(_ trackIDs: [String], trackID: String) -> (previous: String?, next: String?) {
        guard let index = trackIDs.firstIndex(of: trackID) else { return (nil, nil) }
        return (index > 0 ? trackIDs[index - 1] : nil, index + 1 < trackIDs.count ? trackIDs[index + 1] : nil)
    }

    /// Places `trackID` before a surviving next anchor, after a surviving previous anchor,
    /// or at the end, matching the Android projection and the Mac.
    static func moving(_ trackID: String, in trackIDs: [String], previousTrackID: String?,
                       nextTrackID: String?) -> [String] {
        var ids = trackIDs.filter { $0 != trackID }
        let index = nextTrackID.flatMap { ids.firstIndex(of: $0) }
            ?? previousTrackID.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 }
            ?? ids.count
        ids.insert(trackID, at: index)
        return ids
    }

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
