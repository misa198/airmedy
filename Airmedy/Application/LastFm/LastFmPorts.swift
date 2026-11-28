import Foundation

/// Last.fm web-service operations. The adapter owns API credentials, signing, and wire mapping.
nonisolated protocol LastFmAPI: Sendable {
    var isConfigured: Bool { get }
    func authorizationURL(callback: URL) throws -> URL
    func session(token: String) async throws -> LastFmSession
    /// Largest profile image, or nil when the profile has none.
    func avatarURL(username: String) async throws -> URL?
    func updateNowPlaying(_ track: LastFmTrack, session: LastFmSession) async throws
    func scrobble(_ track: LastFmTrack, startedAt: Date, session: LastFmSession) async throws
    func setLoved(_ loved: Bool, track: LastFmTrack, session: LastFmSession) async throws
}

/// Durable session storage. Implementations must keep the session key in Keychain.
nonisolated protocol LastFmSessionStore: Sendable {
    func load() async throws -> LastFmSession?
    func save(_ session: LastFmSession) async throws
    func delete() async throws
}

/// Resolves library tracks to Last.fm submission fields at send time.
nonisolated protocol LastFmTrackCatalog: Sendable {
    /// Nil when the track no longer exists.
    func lastFmTrack(id: String) async throws -> LastFmTrack?
}
