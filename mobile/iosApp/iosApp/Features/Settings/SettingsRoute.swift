import SwiftUI

/// Destinations pushed onto the Settings tab's navigation stack, mirroring the
/// Android settings hierarchy.
enum SettingsRoute: String, Hashable, Identifiable {
    case appearance
    case sync
    case playback
    case songTransition
    case volumeNormalization
    case equalizer
    case integration
    case lastFm
    case lyrics
    case about

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .appearance: "settings_appearance"
        case .sync: "settings_sync"
        case .playback: "settings_playback"
        case .songTransition: "song_transition_title"
        case .volumeNormalization: "playback_volume_normalization"
        case .equalizer: "equalizer_title"
        case .integration: "settings_integration"
        case .lastFm: "lastfm_title"
        case .lyrics: "lyrics_title"
        case .about: "settings_about"
        }
    }

    @ViewBuilder
    var destination: some View {
        switch self {
        case .appearance: AppearanceSettingsView()
        case .sync: SyncSettingsView()
        case .playback: PlaybackSettingsView()
        case .songTransition: SongTransitionSettingsView()
        case .volumeNormalization: VolumeNormalizationSettingsView()
        case .equalizer: EqualizerSettingsView()
        case .integration: IntegrationSettingsView()
        case .lastFm: LastFmSettingsView()
        case .lyrics: LyricsSettingsView()
        case .about: AboutSettingsView()
        }
    }
}

extension View {
    func settingsListTopMargin() -> some View {
        contentMargins(.top, 16, for: .scrollContent)
    }

    /// Shared chrome for a pushed settings page.
    func settingsPage(_ route: SettingsRoute) -> some View {
        settingsListTopMargin()
            .navigationTitle(Text(route.title))
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("screen.settings.\(route.rawValue)")
    }
}

/// Resolves a manually keyed format string from the string catalog.
func localizedFormat(_ key: String.LocalizationValue, _ arguments: any CVarArg...) -> String {
    String(format: String(localized: key), locale: .current, arguments: arguments)
}
