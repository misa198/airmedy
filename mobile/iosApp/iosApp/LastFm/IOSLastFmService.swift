import Foundation
import Observation
import OSLog
import SharedLogic

@MainActor
@Observable
final class IOSLastFmService {
    private enum Phase {
        case unloaded, loading, disconnected, authorizing, exchanging, connected, disconnecting
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "me.misa198.airmedy", category: "lastfm")
    private let client: LastFmClient
    private let store: LastFmSessionStore
    private let tracks: @Sendable (String) async throws -> LastFmTrack?
    private let tracker = LastFmScrobbleTracker()
    private var phase = Phase.unloaded
    @ObservationIgnored private var account: LastFmAccount?
    @ObservationIgnored private var sessionID: UUID?
    @ObservationIgnored private var attemptID: UUID?
    @ObservationIgnored private var avatarTask: Task<Void, Never>?
    private(set) var username: String?
    private(set) var avatarURL: URL?
    private(set) var failed = false

    init(client: LastFmClient, store: LastFmSessionStore,
         tracks: @escaping @Sendable (String) async throws -> LastFmTrack? = { _ in nil }) {
        self.client = client
        self.store = store
        self.tracks = tracks
    }

    var configured: Bool { client.configured }
    var working: Bool { phase == .unloaded || phase == .loading || phase == .exchanging || phase == .disconnecting }

    func restore() async {
        guard phase == .unloaded else { return }
        phase = .loading
        guard configured else {
            phase = .disconnected
            return
        }
        do {
            if let saved = try await store.load() {
                connect(saved)
            } else {
                phase = .disconnected
            }
        } catch {
            phase = .disconnected
            failed = true
        }
    }

    func beginAuthorization() -> URL? {
        guard phase == .disconnected || phase == .authorizing,
              let url = client.authorizationURL else { return nil }
        failed = false
        phase = .authorizing
        return url
    }

    func authorizationOpenFailed() {
        guard phase == .authorizing else { return }
        phase = .disconnected
        failed = true
    }

    func completeAuthorization(_ url: URL) async {
        guard phase == .authorizing, LastFmClient.isCallback(url) else { return }
        guard let token = LastFmClient.token(from: url) else {
            authorizationOpenFailed()
            return
        }
        phase = .exchanging
        do {
            let authorized = try await client.account(token: token)
            try await store.save(authorized)
            connect(authorized)
        } catch {
            phase = .disconnected
            failed = true
        }
    }

    func disconnect() async {
        guard phase == .connected else { return }
        phase = .disconnecting
        failed = false
        do {
            try await store.remove()
            avatarTask?.cancel()
            avatarTask = nil
            avatarURL = nil
            username = nil
            account = nil
            sessionID = nil
            phase = .disconnected
        } catch {
            phase = .connected
            failed = true
        }
    }

    func reportPlayback(_ track: LastFmTrack, attempt: LastFmPlayback, positionMs: Int64, durationMs: Int64) {
        guard !Task.isCancelled, phase == .connected, let account, let sessionID else { return }
        if attempt.id != attemptID {
            tracker.start(trackId: track.id)
            attemptID = attempt.id
        }
        let events = tracker.update(trackId: track.id, positionMs: positionMs, durationMs: durationMs, playing: true)
        guard !events.isEmpty else { return }
        let submissions: [LastFmClient.Submission] = events.map { $0 == .nowplaying ? .nowPlaying : .scrobble }
        Task {
            for method in submissions {
                guard self.sessionID == sessionID, phase == .connected else { return }
                await submit(method, track: track, account: account, durationMs: durationMs,
                             timestamp: method == .scrobble ? attempt.startedAt : nil)
            }
        }
    }

    /// Called after an individual local Favorites toggle commits. A remote
    /// failure is logged and leaves the local change in place.
    func setLoved(trackID: String, loved: Bool) async {
        guard phase == .connected, let sessionID else { return }
        let track: LastFmTrack?
        do {
            track = try await tracks(trackID)
        } catch {
            Self.logger.notice("Last.fm love lookup failed")
            return
        }
        guard let track, self.sessionID == sessionID else { return }
        await setLoved(track, loved: loved)
    }

    func setLoved(_ track: LastFmTrack, loved: Bool) async {
        guard phase == .connected, let account else { return }
        await submit(loved ? .love : .unlove, track: track, account: account)
    }

    private func connect(_ account: LastFmAccount) {
        let id = UUID()
        self.account = account
        sessionID = id
        attemptID = nil
        username = account.name
        phase = .connected
        avatarTask = Task { [weak self, client] in
            let url = try? await client.avatarURL(username: account.name)
            guard let self, sessionID == id, !Task.isCancelled else { return }
            avatarURL = url
        }
    }

    private func submit(_ method: LastFmClient.Submission, track: LastFmTrack, account: LastFmAccount,
                        durationMs: Int64 = 0, timestamp: Int64? = nil) async {
        do {
            try await client.submit(method, track: track, account: account, durationMs: durationMs, timestamp: timestamp)
        } catch {
            Self.logger.notice("Last.fm submission failed for \(method.rawValue, privacy: .public)")
        }
    }
}
