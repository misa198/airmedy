import Foundation

nonisolated struct SavedPlayback: Sendable, Codable {
    var original: [String] = []
    var order: [String] = []
    var currentID: String?
    var position = 0.0
    var volume = 1.0
    var muted = false
    var shuffle = false
    var repeatMode: RepeatMode = .off
    var crossfadeSeconds = 0
    var maxQueueSize = 1000
    var eqEnabled = false
    var activeEQ = "flat"
    var eqPreamp = 0.0
    var stereoWidth = 100.0
    var eqOverrides: [String: [Double]] = [:]
    var customEQ: [EQProfile] = []
    var normalizationEnabled = false
    var normalizationMode: NormalizationMode = .track
    var normalizationTarget = -14.0
    var normalizationPreventClip = true
    var preventSleep = false
    var autoAdvanceNotifications = true
}

nonisolated struct PlaybackSnapshot: Sendable {
    var state: PlaybackState = .stopped
    var current: Track?
    var queue: [Track] = []
    var position = 0.0 {
        didSet { positionSampledAt = .now }
    }
    var positionSampledAt = ContinuousClock.now
    var volume = 1.0
    var muted = false
    var shuffle = false
    var repeatMode: RepeatMode = .off
    var crossfadeSeconds = 0
    /// The overlap in progress; nil outside a crossfade.
    var crossfade: PlaybackCrossfade?
    var maxQueueSize = 1000
    var eqEnabled = false
    var activeEQ = "flat"
    var eqPreamp = 0.0
    var stereoWidth = 100.0
    var stereoWidthAvailable = true
    var profiles: [EQProfile] = EQPreset.builtIns
    var analysisEnabled = false
    var moodRadioActive = false
    var normalizationEnabled = false
    var normalizationMode: NormalizationMode = .track
    var normalizationTarget = -14.0
    var normalizationPreventClip = true
    var preventSleep = false
    var autoAdvanceNotifications = true
    /// Colors of the current track's artwork; nil without artwork or until extracted.
    var theme: ThemeColors?
    var lyrics = PlaybackLyrics()
    var error: String?

    static let positionSampleInterval: Duration = .milliseconds(500)

    func lyricsPosition(at instant: ContinuousClock.Instant) -> Double {
        guard position.isFinite else { return 0 }
        guard state == .playing else { return position }
        let elapsed = min(Self.positionSampleInterval, max(.zero, positionSampledAt.duration(to: instant)))
        let parts = elapsed.components
        let projected = position + Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        guard let duration = current?.duration, duration > 0 else { return projected }
        return min(Double(duration), projected)
    }
}

/// A crossfade that made `incomingID` current at `startedAt` and overlaps the outgoing
/// track for `duration` seconds.
nonisolated struct PlaybackCrossfade: Sendable, Equatable {
    var incomingID: String
    var duration: Double
    var startedAt: ContinuousClock.Instant
}

nonisolated struct PlaybackLyrics: Sendable, Equatable {
    var lyric: Lyric?
    var loading = false
    var failed = false
}

nonisolated enum PlaybackEvent: Sendable {
    case ended, play, pause, next, previous, seek(Double), failure(String)
}

nonisolated protocol PlaybackRepository: Sendable {
    func playbackTracks(offset: Int, limit: Int) async throws -> [Track]
    /// Samples the whole library and returns the selected tracks in library order.
    func samplePlaybackTracks(limit: Int) async throws -> [Track]
    func recentlyAddedTracks(limit: Int) async throws -> [Track]
    func albumTracks(id: String, offset: Int, limit: Int?) async throws -> [Track]
    /// Returns tracks in the requested ID order, omitting missing IDs.
    func playbackTracks(ids: [String]) async throws -> [Track]
    /// Returns ranked matches, excluding the seed and supplied IDs before applying the limit.
    func similarTracks(seedID: String, excluding ids: [String], limit: Int) async throws -> [Track]
    func accessibleFolder(for path: String) async throws -> AccessibleFolder?
    func loadPlayback() async throws -> SavedPlayback
    func savePlayback(_ state: SavedPlayback) async throws
    func analysisEnabled() async throws -> Bool
    func gainMetrics(trackID: String, albumID: String?) async throws -> GainMetrics?
}

nonisolated protocol PlaybackAudio: Sendable {
    func prepare() async throws
    func supportsStereoWidth() async -> Bool
    func load(path: String, folder: AccessibleFolder) async throws
    func enqueue(path: String, folder: AccessibleFolder) async throws
    func clearEnqueued() async
    func setCrossfade(_ seconds: Double) async
    func beginCrossfade(duration: Double, nextGainDB: Double) async throws
    func startPreloaded(nextGainDB: Double) async throws
    func finishCrossfade() async
    func applyEQ(profile: EQProfile, enabled: Bool, preamp: Double, width: Double) async
    func preampGain(_ db: Double) async
    func play() async throws
    func pause() async throws
    func stop() async
    func seek(_ seconds: Double) async throws
    func volume(_ value: Double, muted: Bool) async
    func position() async -> Double
    func events() async -> AsyncStream<PlaybackEvent>
    func nowPlaying(track: Track?, state: PlaybackState, position: Double, revision: UInt64) async
    func close() async
}

/// Live output spectrum for visualizers. Calls are synchronous and cheap so a
/// display timer can poll them; metering costs audio-thread work only while enabled.
nonisolated protocol PlaybackSpectrum: Sendable {
    func setMetering(_ enabled: Bool)
    /// `count` log-spaced band levels in 0...1, or nil when no fresh output audio exists.
    func levels(count: Int) -> [Float]?
}

nonisolated protocol ArtworkPaletteExtractor: Sendable {
    /// Nil when the key has no readable cached artwork.
    func palette(for artworkKey: String) async throws -> ThemeColors?
}

nonisolated protocol PlaybackPower: Sendable {
    func setActive(_ active: Bool) async
}

nonisolated protocol TrackTransitionNotifier: Sendable {
    func notify(_ track: Track) async
}
