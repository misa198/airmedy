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
                .environment(dependencies.playbackPreferences)
                .airmedyTheme(themePreferences.themeMode)
                .onOpenURL(perform: open)
                .onChange(of: dependencies.syncModel.libraryRevision) {
                    dependencies.playback.libraryChanged()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { dependencies.playback.persist() }
        }
    }

    /// An `airmedy://pair/v2` link copied from the desktop opens Sync Settings and pairs.
    private func open(_ url: URL) {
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
    let playbackPreferences: PlaybackPreferences

    init() {
        let identity = PairingIdentityStore()
        let store = SyncModel.openStore()
        syncModel = SyncModel(identity: identity, session: SyncSession(), discovery: TrustedDesktopDiscovery(), store: store)
        playbackPreferences = PlaybackPreferences()
        let library: any PlaybackLibrary = store ?? UnavailablePlaybackLibrary()
        let service = PlaybackService(library: library, controls: NowPlayingControls()) {
            try? identity.mobileID()
        }
        playback = PlaybackModel(service: service)
        playback.start(preferences: playbackPreferences)
    }
}

/// Used when the library mirror cannot be opened: nothing is playable and no history is kept.
private struct UnavailablePlaybackLibrary: PlaybackLibrary {
    func playbackItem(trackID: String) throws -> PlaybackItem? { nil }
    func availableTrackIDs(_ trackIDs: [String]) throws -> Set<String> { [] }
    func queueEntries(_ trackIDs: [String]) throws -> [String: QueueEntry] { [:] }
    func albumLoudness(albumID: String) throws -> [PlaybackItem.Loudness] { [] }
    func hasLoudnessAnalysis() throws -> Bool { false }
    func recordListening(_ write: any ListeningWrite) throws {}
    func recoverListening(now: Int64, before: Int64) throws {}
}
