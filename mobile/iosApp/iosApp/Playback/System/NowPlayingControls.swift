import MediaPlayer
import OSLog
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
    private let favoriteMembership: @MainActor (String) async throws -> Bool?
    private let updateFavoriteMembership: @MainActor (String, Bool) async throws -> Void
    private var favoriteTrackID: String?
    private var favoriteTarget: Any?
    private var favoriteRefresh: Task<Void, Never>?
    private var likeCommand: MPFeedbackCommand { MPRemoteCommandCenter.shared().likeCommand }

    init(favoriteMembership: @escaping @MainActor (String) async throws -> Bool?,
         updateFavoriteMembership: @escaping @MainActor (String, Bool) async throws -> Void) {
        self.favoriteMembership = favoriteMembership
        self.updateFavoriteMembership = updateFavoriteMembership
    }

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
        setFavoriteTrack(nil)
    }

    func update(_ info: NowPlayingInfo) {
        setFavoriteTrack(info.trackID)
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
        setFavoriteTrack(nil)
        artworkURL = nil
        artwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func setFavoriteTrack(_ trackID: String?) {
        guard trackID != favoriteTrackID else { return }
        favoriteRefresh?.cancel()
        favoriteRefresh = nil
        likeCommand.isEnabled = false
        likeCommand.isActive = false
        if let favoriteTarget { likeCommand.removeTarget(favoriteTarget) }
        favoriteTarget = nil
        favoriteTrackID = trackID
        guard let trackID else { return }

        favoriteTarget = likeCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPFeedbackCommandEvent else { return .commandFailed }
            let isFavorite = !event.isNegative
            Task { @MainActor in await self?.setFavorite(isFavorite, for: trackID) }
            return .success
        }
        refreshFavorite()
    }

    func refreshFavorite() {
        favoriteRefresh?.cancel()
        guard let trackID = favoriteTrackID else { return }
        favoriteRefresh = Task { [weak self, favoriteMembership] in
            do {
                let isFavorite = try await favoriteMembership(trackID)
                guard !Task.isCancelled else { return }
                self?.applyFavoriteMembership(isFavorite)
            } catch {
                guard !Task.isCancelled else { return }
                self?.applyFavoriteMembership(nil)
                Log.playback.error("Unable to load Now Playing Favorites membership: \(String(describing: error))")
            }
        }
    }

    func setFavorite(_ isFavorite: Bool, for trackID: String) async {
        guard trackID == favoriteTrackID else { return }
        do {
            try await updateFavoriteMembership(trackID, isFavorite)
        } catch {
            Log.playback.error("Unable to update Now Playing Favorites membership: \(String(describing: error))")
        }
        refreshFavorite()
    }

    private func applyFavoriteMembership(_ isFavorite: Bool?) {
        likeCommand.isActive = isFavorite == true
        likeCommand.localizedTitle = isFavorite == true
            ? String(localized: "track_context_remove_from_favorites")
            : String(localized: "track_context_add_to_favorites")
        likeCommand.isEnabled = isFavorite != nil
    }
}

struct NowPlayingInfo: Equatable, Sendable {
    var trackID: String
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
