import SwiftUI

struct LibraryDetailTrackActions: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(PlayerLyricsModel.self) private var lyrics: PlayerLyricsModel?

    let track: LibraryDetailTrack
    @Binding var sheet: LibraryTrackSheet?

    var body: some View {
        if let queue = playback?.snapshot.queue, queue.currentTrackID != track.id {
            LibraryQueueActions(trackIDs: [track.id], showAddToQueue: !queue.trackIDs.contains(track.id))
        }
        Button("track_context_track_info", systemImage: "info.circle") { sheet = .info(track.id) }
        if lyrics != nil {
            Button("track_context_find_lyrics", systemImage: "magnifyingglass") {
                sheet = .lyrics(FindLyricsTrack(id: track.id, title: track.title, artist: track.lyricsArtist,
                                                durationSeconds: Double(track.duration)))
            }
        }
    }
}

enum LibraryTrackSheet: Identifiable {
    case info(String)
    case lyrics(FindLyricsTrack)

    var id: String {
        switch self {
        case .info(let id): "info-\(id)"
        case .lyrics(let track): "lyrics-\(track.id)"
        }
    }
}

struct LibraryTrackSheetContent: View {
    @Environment(PlayerLyricsModel.self) private var lyrics: PlayerLyricsModel?

    let sheet: LibraryTrackSheet

    var body: some View {
        switch sheet {
        case .info(let id):
            LibraryTrackInfoView(trackID: id)
        case .lyrics(let track):
            if let lyrics {
                FindLyricsView(track: track, lyrics: lyrics)
            }
        }
    }
}
