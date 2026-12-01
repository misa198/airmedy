import MediaPlayer
import UIKit

enum RemoteCommand: Sendable {
    case play, pause, togglePlayPause, next, previous, seek(Double)
}

/// Lock Screen, Control Center, CarPlay and headset commands plus Now Playing info.
@MainActor
final class NowPlayingControls {
    private var targets: [(command: MPRemoteCommand, target: Any)] = []
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?

    /// Routes remote commands to `handler`, replacing any earlier registration.
    func setup(_ handler: @escaping @Sendable (RemoteCommand) -> Void) {
        teardown()
        let center = MPRemoteCommandCenter.shared()
        let routes: [(MPRemoteCommand, (MPRemoteCommandEvent) -> RemoteCommand?)] = [
            (center.playCommand, { _ in .play }),
            (center.pauseCommand, { _ in .pause }),
            (center.togglePlayPauseCommand, { _ in .togglePlayPause }),
            (center.nextTrackCommand, { _ in .next }),
            (center.previousTrackCommand, { _ in .previous }),
            (center.changePlaybackPositionCommand, { event in
                (event as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) }
            }),
        ]
        for (command, map) in routes {
            command.isEnabled = true
            let target = command.addTarget { event in
                guard let mapped = map(event) else { return .commandFailed }
                handler(mapped)
                return .success
            }
            targets.append((command, target))
        }
    }

    func teardown() {
        for (command, target) in targets { command.removeTarget(target) }
        targets.removeAll()
    }

    func update(_ info: NowPlayingInfo) {
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: info.title,
            MPMediaItemPropertyArtist: info.artist,
            MPMediaItemPropertyAlbumTitle: info.album,
            MPMediaItemPropertyPlaybackDuration: info.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: info.position,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: info.playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if info.queueCount > 0 {
            values[MPNowPlayingInfoPropertyPlaybackQueueIndex] = info.queueIndex
            values[MPNowPlayingInfoPropertyPlaybackQueueCount] = info.queueCount
        }
        if artworkURL != info.artworkURL {
            artworkURL = info.artworkURL
            artwork = info.artworkURL.flatMap { UIImage(contentsOfFile: $0.path) }.map { image in
                MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            }
        }
        // The system keeps the previous artwork when the key is omitted.
        values[MPMediaItemPropertyArtwork] = artwork ?? MPMediaItemArtwork(boundsSize: CGSize(width: 1, height: 1)) { _ in
            UIImage()
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = values
    }

    func clear() {
        artworkURL = nil
        artwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

struct NowPlayingInfo: Equatable, Sendable {
    var title: String
    var artist: String
    var album: String
    var artworkURL: URL?
    var duration: Double
    var position: Double
    var playing: Bool
    var queueIndex: Int
    var queueCount: Int
}
