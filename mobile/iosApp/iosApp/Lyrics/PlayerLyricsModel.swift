import Foundation
import Observation
import SharedLogic

/// The current track's lyric for the player, mirroring Android's `MainActivity` wiring: the
/// preferred source decides between the desktop and provider lyric, a missing provider lyric is
/// looked up automatically, and a Find Lyrics choice shows immediately.
@MainActor
@Observable
final class PlayerLyricsModel {
    private(set) var trackID: String?
    /// Nil until the current track's stored lyrics are read.
    private(set) var stored: StoredLyrics? { didSet { revision += 1 } }
    /// A Find Lyrics choice for the current track; it wins over both stored lyrics.
    private(set) var manual: Lyric? { didSet { revision += 1 } }
    /// Changes whenever the stored or chosen lyrics change, so views re-prepare only then.
    private(set) var revision = 0
    private(set) var fetchingTrackID: String?

    @ObservationIgnored private let service: TrackLyricsService
    @ObservationIgnored private let preferences: LyricsPreferences
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    /// The track whose automatic lookup already ran while it was needed, so a failed lookup does
    /// not repeat until the track changes or the need ends (Android `LaunchedEffect` keys).
    @ObservationIgnored private var fetchKey: String?
    @ObservationIgnored private var fetchToken: UUID?

    init(service: TrackLyricsService, preferences: LyricsPreferences) {
        self.service = service
        self.preferences = preferences
    }

    /// The lyric to show, or nil when the track has none.
    var lyric: Lyric? {
        manual ?? Self.preferredLyric(preferences.preferredSource, desktop: stored?.desktop, provider: stored?.provider)
    }

    var isLoading: Bool {
        guard let trackID else { return false }
        return (stored == nil && manual == nil) || fetchingTrackID == trackID
    }

    nonisolated static func preferredLyric(_ source: LyricsSourceOption, desktop: Lyric?, provider: Lyric?) -> Lyric? {
        switch source {
        case .desktop: desktop ?? provider
        case .autoFetch: provider ?? desktop
        }
    }

    /// Whether automatic lookup should run: no provider lyric yet, and either Auto Fetch is
    /// preferred or the desktop has no lyric text.
    nonisolated static func needsProviderLyric(_ source: LyricsSourceOption, stored: StoredLyrics?, hasManual: Bool) -> Bool {
        guard let stored, !hasManual, stored.provider == nil else { return false }
        return source == .autoFetch || (stored.desktop?.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    func setTrack(_ trackID: String?) {
        guard trackID != self.trackID else { return }
        self.trackID = trackID
        manual = nil
        stored = nil
        fetchKey = nil
        cancelFetch()
        reload()
    }

    /// Rereads the stored lyrics, for example after a sync activated a new snapshot.
    func reload() {
        loadTask?.cancel()
        guard let trackID else {
            loadTask = nil
            return
        }
        loadTask = Task { [service] in
            let stored: StoredLyrics
            do {
                stored = try await service.storedLyrics(trackID: trackID) ?? StoredLyrics()
            } catch {
                Log.lyrics.error("Stored lyrics could not be read: \(String(describing: error), privacy: .public)")
                stored = StoredLyrics()
            }
            guard !Task.isCancelled, trackID == self.trackID else { return }
            self.stored = stored
            updateLookup()
        }
    }

    /// Re-evaluates automatic lookup after the preferred source changed.
    func preferencesChanged() {
        updateLookup()
    }

    func search(trackID: String, title: String, artist: String) async throws -> [LyricsSearchResult] {
        try await service.search(trackID: trackID, title: title, artist: artist)
    }

    /// Persists a Find Lyrics choice; the current track shows it at once.
    func select(_ result: LyricsSearchResult, trackID: String) async throws {
        try await service.select(result.lyric, trackID: trackID)
        guard trackID == self.trackID else { return }
        manual = result.lyric
        stored?.provider = result.lyric
        updateLookup()
    }

    private func updateLookup() {
        guard let trackID,
              Self.needsProviderLyric(preferences.preferredSource, stored: stored, hasManual: manual != nil) else {
            fetchKey = nil
            cancelFetch()
            return
        }
        guard fetchKey != trackID else { return }
        fetchKey = trackID
        fetchingTrackID = trackID
        let token = UUID()
        fetchToken = token
        fetchTask = Task { [service] in
            defer {
                if fetchToken == token { fetchingTrackID = nil }
            }
            do {
                let provider = try await service.fetch(trackID: trackID)
                guard !Task.isCancelled, trackID == self.trackID, let provider else { return }
                stored?.provider = provider
            } catch {
                guard !Task.isCancelled else { return }
                // Never log lyric text or track metadata.
                Log.lyrics.notice("Automatic lyrics lookup failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    private func cancelFetch() {
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken = nil
        fetchingTrackID = nil
    }
}
