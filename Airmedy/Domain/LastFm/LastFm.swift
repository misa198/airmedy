import Foundation

/// An authorized Last.fm web-service session. `key` is a credential and belongs only in Keychain.
nonisolated struct LastFmSession: Sendable, Equatable {
    let username: String
    let key: String
}

/// Track fields sent to `track.updateNowPlaying`, `track.scrobble`, and `track.love`.
nonisolated struct LastFmTrack: Sendable, Equatable {
    var artist: String
    var title: String
    var album: String?
    var albumArtist: String?
    var trackNumber: Int?
    /// Whole seconds, matching Library `Track.duration`.
    var duration: Int?

    init(artist: String, title: String, album: String? = nil, albumArtist: String? = nil,
         trackNumber: Int? = nil, duration: Int? = nil) {
        self.artist = artist
        self.title = title
        self.album = album
        self.albumArtist = albumArtist
        self.trackNumber = trackNumber
        self.duration = duration
    }

    /// Desktop mapping: first artist, album unless empty/"Unknown Album", positive number and duration only.
    init(track: Track, albumArtist: String?) {
        let album = track.albumTitle
        self.init(artist: track.artists.first?.name ?? "",
                  title: track.title,
                  album: album.isEmpty || album == "Unknown Album" ? nil : album,
                  albumArtist: albumArtist.flatMap { $0.isEmpty ? nil : $0 },
                  trackNumber: track.trackNumber > 0 ? track.trackNumber : nil,
                  duration: track.duration > 0 ? track.duration : nil)
    }
}

nonisolated enum LastFmError: Error, Equatable {
    /// The build has no API key/secret.
    case notConfigured
    /// A callback arrived without a Connect started in this process, or with a malformed token.
    case unexpectedCallback
    /// Last.fm returned an error payload.
    case api(code: Int, message: String)
    case invalidResponse
    /// Last.fm accepted the request but ignored the scrobble (`ignoredMessage` code).
    case scrobbleIgnored(code: Int)
}
