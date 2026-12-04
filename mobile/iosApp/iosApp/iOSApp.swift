import SharedLogic
import SwiftUI

@main
struct iOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var router = AppRouter()
    @State private var themePreferences = ThemePreferences()
    /// App-scoped: pairing, the desktop session and playback outlive any one screen.
    @State private var dependencies = AppDependencies()

    var body: some Scene {
        WindowGroup {
            AppShellView(router: router)
                .environment(themePreferences)
                .environment(dependencies.syncModel)
                .environment(dependencies.playback)
                .environment(dependencies.lastFm)
                .environment(dependencies.playbackPreferences)
                .environment(dependencies.lyricsPreferences)
                .environment(dependencies.lyricsPluginSettings)
                .environment(dependencies.lyrics)
                .airmedyTheme(themePreferences.themeMode)
                .task { await dependencies.lastFm.restore() }
                .task {
                    // Like Android's dev flavor, local Debug builds do not announce releases.
                    #if !DEBUG
                    dependencies.appUpdate.checkOnce()
                    #endif
                }
                .sheet(item: Binding(get: { dependencies.appUpdate.pending },
                                     set: { if $0 == nil { dependencies.appUpdate.dismiss() } })) { update in
                    AppUpdateSheet(update: update) { dependencies.appUpdate.dismiss() }
                        .airmedyTheme(themePreferences.themeMode)
                }
                .onOpenURL(perform: open)
                .onChange(of: dependencies.syncModel.libraryRevision) {
                    dependencies.playback.libraryChanged()
                    dependencies.lyrics.reload()
                    dependencies.nowPlayingControls.refreshFavorite()
                }
                .onChange(of: dependencies.syncModel.playlistRevision) {
                    dependencies.nowPlayingControls.refreshFavorite()
                }
                .onChange(of: dependencies.playback.item?.trackID, initial: true) { _, trackID in
                    dependencies.lyrics.setTrack(trackID)
                }
                .onChange(of: dependencies.lyricsPreferences.preferredSource) {
                    dependencies.lyrics.preferencesChanged()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { dependencies.playback.persist() }
        }
    }

    /// An `airmedy://pair/v2` link copied from the desktop opens Sync Settings and pairs.
    private func open(_ url: URL) {
        if LastFmClient.isCallback(url) {
            Task { await dependencies.lastFm.completeAuthorization(url) }
            return
        }
        guard url.scheme == "airmedy", url.host == "pair" else { return }
        router.select(.settings)
        router.popToRoot(.settings)
        router.push(SettingsRoute.sync, in: .settings)
        dependencies.syncModel.openPairingLink(url.absoluteString)
    }
}

/// The composition root: one library mirror and device identity shared by sync
/// and playback, constructed once for the app's lifetime.
@MainActor
final class AppDependencies {
    let syncModel: SyncModel
    let playback: PlaybackModel
    let nowPlayingControls: NowPlayingControls
    let lastFm: IOSLastFmService
    let playbackPreferences: PlaybackPreferences
    let lyricsPreferences: LyricsPreferences
    /// Shared lyrics plugin management and lookup, backed by the Lua sandbox.
    let lyricsPlugins: LyricsPluginService
    let lyricsPluginSettings: LyricsPluginSettingsModel
    /// The current track's lyric, looked up automatically when needed.
    let lyrics: PlayerLyricsModel
    /// The once-per-session startup update notice.
    let appUpdate = AppUpdateModel()

    init() {
        let identity = PairingIdentityStore()
        let store = SyncModel.openStore()
        syncModel = SyncModel(identity: identity, session: SyncSession(), discovery: TrustedDesktopDiscovery(), store: store)
        playbackPreferences = PlaybackPreferences()
        let library: any PlaybackLibrary = store ?? UnavailablePlaybackLibrary()
        let lastFm = IOSLastFmService(client: LastFmClient(bundle: .main), store: LastFmSessionStore()) { [store] trackID in
            try await store?.lastFmTrack(trackID: trackID)
        }
        self.lastFm = lastFm
        syncModel.onFavoriteToggled = { trackID, isFavorite in
            Task { await lastFm.setLoved(trackID: trackID, loved: isFavorite) }
        }
        nowPlayingControls = NowPlayingControls(
            favoriteMembership: { [syncModel] trackID in
                try await syncModel.trackMenuContext(trackID: trackID)?.isFavorite
            },
            updateFavoriteMembership: { [syncModel] trackID, isFavorite in
                try await syncModel.setFavorite(trackID, isFavorite: isFavorite)
            })
        let service = PlaybackService(library: library, controls: nowPlayingControls, lastFm: lastFm) {
            try? identity.mobileID()
        }
        playback = PlaybackModel(service: service)
        lyricsPreferences = LyricsPreferences()
        lyricsPlugins = LyricsPluginService(store: IOSLyricsPluginStore(), settings: IOSLyricsPluginSettings(),
                                            budgetMillis: 34_000, providerTimeoutMillis: 12_000)
        lyricsPluginSettings = LyricsPluginSettingsModel(service: lyricsPlugins)
        let lyricsLibrary: any LyricsLibrary = store ?? UnavailableLyricsLibrary()
        lyrics = PlayerLyricsModel(
            service: TrackLyricsService(library: lyricsLibrary, lookup: PluginLyricsLookup(service: lyricsPlugins)),
            preferences: lyricsPreferences)
        playback.start(preferences: playbackPreferences)
    }
}

/// Used when the library mirror cannot be opened: no track has lyrics.
private struct UnavailableLyricsLibrary: LyricsLibrary {
    func storedLyrics(trackID: String) throws -> StoredLyrics? { nil }
    func lyricsQuery(trackID: String) throws -> LyricsPluginQuery? { nil }
    func saveProviderLyric(_ lyric: Lyric, trackID: String, replace: Bool) throws {
        if replace { throw LyricsLibraryError.trackUnavailable }
    }
}

/// Used when the library mirror cannot be opened: nothing is playable and no history is kept.
private struct UnavailablePlaybackLibrary: PlaybackLibrary {
    func playbackItem(trackID: String) throws -> PlaybackItem? { nil }
    func availableTrackIDs(_ trackIDs: [String]) throws -> Set<String> { [] }
    func queueEntries(_ trackIDs: [String]) throws -> [String: QueueEntry] { [:] }
    func albumLoudness(albumID: String) throws -> [PlaybackItem.Loudness] { [] }
    func hasLoudnessAnalysis() throws -> Bool { false }
    func moodRadioTracks() throws -> [MoodRadioTrack] { [] }
    func recordListening(_ write: any ListeningWrite) throws {}
    func recoverListening(now: Int64, before: Int64) throws {}
}
