import Foundation

nonisolated struct LastFmStatus: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case disconnected
        /// The browser was opened; waiting for the `airmedy://auth` callback.
        case authorizing
        /// Exchanging the callback token for a session.
        case completing
        case connected
    }

    enum Failure: Sendable, Equatable {
        case notConfigured
        case unexpectedCallback
        case service(String)
    }

    var isLoaded = false
    var phase = Phase.disconnected
    var username = ""
    var avatarURL: URL?
    var failure: Failure?

    var isConnected: Bool { phase == .connected }
}

/// Last.fm account lifecycle and submissions (desktop `internal/app/lastfm`).
///
/// Playback thresholds arrive through `ScrobbleSink`, favorite flips through
/// `favoriteChanged`. Both enqueue and return immediately; one owned worker resolves the
/// track and posts in order, so network latency never reaches playback or listening writes.
actor LastFmService {
    private enum Submission: Sendable {
        case nowPlaying(trackID: String)
        case scrobble(trackID: String, startedAt: Date)
        case loved(trackID: String, Bool)

        var trackID: String {
            switch self {
            case .nowPlaying(let id), .scrobble(let id, _), .loved(let id, _): id
            }
        }

        var label: String {
            switch self {
            case .nowPlaying(let id): "now playing \(id)"
            case .scrobble(let id, _): "scrobble \(id)"
            case .loved(let id, let loved): "\(loved ? "love" : "unlove") \(id)"
            }
        }
    }

    static let submissionQueueSize = 64

    static let callbackURL = URL(string: "airmedy://auth")!

    private let api: any LastFmAPI
    private let store: any LastFmSessionStore
    private var session: LastFmSession?
    private var status = LastFmStatus()
    private var subscribers: [UUID: AsyncStream<LastFmStatus>.Continuation] = [:]
    private var completion: Task<Void, Never>?
    private var avatar: Task<Void, Never>?
    private var closed = false
    private let catalog: (any LastFmTrackCatalog)?
    private let report: @Sendable (String) -> Void
    /// Non-error pipeline notes (queued, skipped) for diagnosing missing scrobbles.
    private let trace: (@Sendable (String) -> Void)?
    private let submissions: AsyncStream<Submission>
    private nonisolated let submissionInput: AsyncStream<Submission>.Continuation
    private var submitter: Task<Void, Never>?

    init(api: any LastFmAPI, store: any LastFmSessionStore, catalog: (any LastFmTrackCatalog)? = nil,
         report: @escaping @Sendable (String) -> Void = { _ in },
         trace: (@Sendable (String) -> Void)? = nil) {
        self.api = api
        self.store = store
        self.catalog = catalog
        self.report = report
        self.trace = trace
        (submissions, submissionInput) = AsyncStream<Submission>.makeStream(
            bufferingPolicy: .bufferingOldest(Self.submissionQueueSize))
    }

    /// Restores the Keychain session and refreshes the avatar (desktop `RefreshUserAvatar`).
    func start() async {
        guard !status.isLoaded, !closed else { return }
        do {
            session = try await store.load()
        } catch {
            status.failure = Self.failure(error)
        }
        guard !closed else { return }
        status.isLoaded = true
        startSubmitter()
        if let session, status.phase == .disconnected {
            status.phase = .connected
            status.username = session.username
            fetchAvatar(for: session.username)
        }
        publish()
    }

    func updates() -> AsyncStream<LastFmStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<LastFmStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(status)
        if closed {
            continuation.finish()
            return stream
        }
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers.removeValue(forKey: id) }

    func currentStatus() -> LastFmStatus { status }

    /// Returns the browser authorization URL and starts accepting one callback.
    /// Calling again while authorizing reopens the same flow.
    func beginAuthorization() -> URL? {
        guard !closed, status.phase == .disconnected || status.phase == .authorizing else { return nil }
        guard api.isConfigured else {
            status.failure = .notConfigured
            publish()
            return nil
        }
        do {
            let url = try api.authorizationURL(callback: Self.callbackURL)
            status.phase = .authorizing
            status.failure = nil
            publish()
            return url
        } catch {
            status.failure = Self.failure(error)
            publish()
            return nil
        }
    }

    /// Handles `airmedy://auth?token=…`. Returns false for URLs that are not Last.fm callbacks.
    /// Tokens are accepted only while a Connect started in this process is pending, so another
    /// app cannot attach an arbitrary Last.fm account by opening the URL.
    @discardableResult
    func handleCallback(_ url: URL) -> Bool {
        guard Self.isCallback(url) else { return false }
        guard !closed, status.phase == .authorizing else { return true }
        guard let token = Self.token(in: url) else {
            status.phase = .disconnected
            status.failure = .unexpectedCallback
            publish()
            return true
        }
        status.phase = .completing
        status.failure = nil
        publish()
        completion = Task { await complete(token: token) }
        return true
    }

    private func complete(token: String) async {
        defer { completion = nil }
        do {
            let session = try await api.session(token: token)
            try Task.checkCancellation()
            try await store.save(session)
            guard !closed else { return }
            self.session = session
            status.phase = .connected
            status.username = session.username
            status.avatarURL = nil
            publish()
            fetchAvatar(for: session.username)
        } catch is CancellationError {
            return
        } catch {
            guard !closed else { return }
            status.phase = .disconnected
            status.failure = Self.failure(error)
            publish()
        }
    }

    /// Removes the Keychain session, or abandons a pending browser authorization.
    func disconnect() async throws {
        switch status.phase {
        case .authorizing:
            status.phase = .disconnected
            publish()
        case .connected:
            try await store.delete()
            avatar?.cancel()
            avatar = nil
            session = nil
            status = LastFmStatus(isLoaded: true)
            publish()
        case .disconnected, .completing:
            return
        }
    }

    func dismissFailure() {
        guard status.failure != nil else { return }
        status.failure = nil
        publish()
    }

    // MARK: Submissions. No-ops while disconnected, like the desktop service.

    func updateNowPlaying(_ track: LastFmTrack) async throws {
        guard let session else { return }
        try await api.updateNowPlaying(track, session: session)
    }

    func scrobble(_ track: LastFmTrack, startedAt: Date) async throws {
        guard let session else { return }
        try await api.scrobble(track, startedAt: startedAt, session: session)
    }

    func setLoved(_ loved: Bool, track: LastFmTrack) async throws {
        guard let session else { return }
        try await api.setLoved(loved, track: track, session: session)
    }

    // MARK: Library and playback events

    /// Love/unlove on an explicit favorite flip only (desktop `AddFavoriteChangeListener`).
    nonisolated func favoriteChanged(_ change: FavoriteChange) {
        enqueue(.loved(trackID: change.trackID, change.isFavorite))
    }

    private nonisolated func enqueue(_ submission: Submission) {
        switch submissionInput.yield(submission) {
        case .enqueued: trace?("Last.fm queued \(submission.label)")
        case .dropped: report("Last.fm submission queue full; dropped \(submission.label)")
        case .terminated: trace?("Last.fm stopped; dropped \(submission.label)")
        @unknown default: break
        }
    }

    /// Submissions queued before the Keychain session loads wait for it; they are
    /// dropped while disconnected, like the desktop service.
    private func startSubmitter() {
        guard submitter == nil, !closed else { return }
        submitter = Task { [submissions] in
            for await submission in submissions {
                guard !Task.isCancelled else { break }
                await self.submit(submission)
            }
        }
    }

    private func submit(_ submission: Submission) async {
        guard let session else { trace?("Last.fm skipped \(submission.label): not connected"); return }
        guard let catalog else { trace?("Last.fm skipped \(submission.label): no track catalog"); return }
        do {
            guard let track = try await catalog.lastFmTrack(id: submission.trackID) else {
                trace?("Last.fm skipped \(submission.label): track not found"); return
            }
            // Last.fm rejects submissions without artist or title; skip instead of failing.
            guard !track.artist.isEmpty, !track.title.isEmpty else {
                trace?("Last.fm skipped \(submission.label): missing artist or title"); return
            }
            switch submission {
            case .nowPlaying: try await api.updateNowPlaying(track, session: session)
            case .scrobble(_, let startedAt): try await api.scrobble(track, startedAt: startedAt, session: session)
            case .loved(_, let loved): try await api.setLoved(loved, track: track, session: session)
            }
        } catch is CancellationError {
        } catch LastFmError.api(let code, _) {
            report("Last.fm \(submission.label) rejected (\(code))")
        } catch LastFmError.scrobbleIgnored(let code) {
            report("Last.fm \(submission.label) ignored by Last.fm (code \(code))")
        } catch {
            let error = error as NSError
            report("Last.fm \(submission.label) failed: \(error.domain) \(error.code)")
        }
    }

    func shutdown() async {
        closed = true
        completion?.cancel()
        avatar?.cancel()
        submissionInput.finish()
        submitter?.cancel()
        await completion?.value
        await avatar?.value
        await submitter?.value
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    // MARK: Private

    private func fetchAvatar(for username: String) {
        avatar?.cancel()
        avatar = Task { [api] in
            // The avatar is cosmetic; a failed lookup leaves the default Last.fm badge.
            guard let url = try? await api.avatarURL(username: username), !Task.isCancelled else { return }
            applyAvatar(url, for: username)
        }
    }

    private func applyAvatar(_ url: URL, for username: String) {
        // A late response must not decorate a different or disconnected account.
        guard status.phase == .connected, status.username == username else { return }
        status.avatarURL = url
        publish()
    }

    private func publish() {
        for continuation in subscribers.values { continuation.yield(status) }
    }

    nonisolated static func isCallback(_ url: URL) -> Bool {
        url.scheme?.lowercased() == callbackURL.scheme && url.host()?.lowercased() == callbackURL.host()
    }

    nonisolated static func token(in url: URL) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        // Last.fm documents an opaque token; accept URL-unreserved ASCII only (desktop does no check).
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let token = items.first(where: { $0.name == "token" })?.value,
              (1...256).contains(token.unicodeScalars.count),
              token.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return token
    }

    private static func failure(_ error: Error) -> LastFmStatus.Failure {
        switch error {
        case LastFmError.notConfigured: .notConfigured
        case LastFmError.unexpectedCallback: .unexpectedCallback
        case LastFmError.api(_, let message): .service(message)
        default: .service(error.localizedDescription)
        }
    }
}

extension LastFmService: ScrobbleSink {
    nonisolated func nowPlaying(trackID: String) { enqueue(.nowPlaying(trackID: trackID)) }
    nonisolated func scrobble(trackID: String, startedAt: Date) { enqueue(.scrobble(trackID: trackID, startedAt: startedAt)) }
}
