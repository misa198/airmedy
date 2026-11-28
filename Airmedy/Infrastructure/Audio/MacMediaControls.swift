import AppKit
import MediaPlayer

nonisolated enum MediaCommand: Sendable {
    case play, pause, togglePlayPause, next, previous, seek(Double)
}

/// macOS remote commands (media keys, Control Center) and Now Playing info.
@MainActor
final class MacMediaControls {
    private var targets: [(command: MPRemoteCommand, target: Any)] = []

    nonisolated init() {}

    /// Routes remote commands to `handler`, replacing any earlier registration.
    func setup(_ handler: @escaping @Sendable (MediaCommand) -> Void) {
        teardown()
        let center = MPRemoteCommandCenter.shared()
        let routes: [(MPRemoteCommand, (MPRemoteCommandEvent) -> MediaCommand?)] = [
            (center.playCommand, { _ in .play }),
            (center.pauseCommand, { _ in .pause }),
            (center.nextTrackCommand, { _ in .next }),
            (center.previousTrackCommand, { _ in .previous }),
            (center.togglePlayPauseCommand, { _ in .togglePlayPause }),
            (center.changePlaybackPositionCommand, { event in
                (event as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) }
            }),
        ]
        for (command, map) in routes {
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

    func update(title: String, artist: String, album: String, duration: Double, position: Double,
                artworkPath: String?, playing: Bool) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        // Control Center keeps the previous artwork when the key is omitted, so a
        // track without artwork gets a blank 1×1 image.
        let image = artworkPath.flatMap { NSImage(contentsOfFile: $0) } ?? NSImage(size: NSSize(width: 1, height: 1))
        info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func updatePosition(_ position: Double, playing: Bool) {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
