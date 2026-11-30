import SwiftUI

struct PlaybackSettingsView: View {
    let model: PlaybackModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                PlaybackGeneralSection(model: model)
                PlaybackPlayerSection(model: model)
                PlaybackTransitionSection(model: model)
                PlaybackNormalizationSection(model: model)
            }
            .settingsPageLayout()
        }
        .toggleStyle(.switch)
    }
}

private struct PlaybackPlayerSection: View {
    let model: PlaybackModel
    @Environment(AppearanceState.self) private var appearance

    var body: some View {
        SettingsSection("settings.playback.player", symbol: "play.laptopcomputer") {
            PlaybackSettingCard {
                PlaybackSettingRow("settings.playback.fullscreen_artwork", detail: { EmptyView() }) {
                    LiquidGlassSelect("settings.playback.fullscreen_artwork", selection: Binding(
                        get: { appearance.fullscreenArtwork }, set: { appearance.fullscreenArtwork = $0 }
                    ), options: FullscreenArtworkMode.allCases, identifier: "playback.fullscreenVinyl") { mode, locale in
                        String(localized: LocalizedStringResource(mode.title, locale: locale))
                    }
                    .frame(width: 200)
                }
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.playback.fullscreen_background", description: "settings.playback.fullscreen_background_desc") {
                    LiquidGlassSelect("settings.playback.fullscreen_background", selection: Binding(
                        get: { appearance.fullscreenBackground }, set: { appearance.fullscreenBackground = $0 }
                    ), options: ArtworkBackgroundMode.allCases, identifier: "playback.fullscreenBackground") { mode, locale in
                        String(localized: LocalizedStringResource(mode.title, locale: locale))
                    }
                    .frame(width: 200)
                }
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.playback.lyrics_background", description: "settings.playback.lyrics_background_desc") {
                    LiquidGlassSelect("settings.playback.lyrics_background", selection: Binding(
                        get: { appearance.lyricsBackground }, set: { appearance.lyricsBackground = $0 }
                    ), options: [.solid, .living], identifier: "playback.lyricsBackground") { mode, locale in
                        String(localized: LocalizedStringResource(mode.title, locale: locale))
                    }
                    .frame(width: 200)
                }
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.playback.living_style", description: "settings.playback.living_style_desc") {
                    LiquidGlassSelect("settings.playback.living_style", selection: Binding(
                        get: { appearance.livingArtworkStyle }, set: { appearance.livingArtworkStyle = $0 }
                    ), options: LivingArtworkStyle.allCases, identifier: "playback.livingArtworkStyle") { style, locale in
                        String(localized: LocalizedStringResource(style.title, locale: locale))
                    }
                    .frame(width: 200)
                    .disabled(appearance.fullscreenBackground != .living && appearance.lyricsBackground != .living)
                }
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.playback.lyrics_glow", description: "settings.playback.lyrics_glow_desc") {
                    Toggle("settings.playback.lyrics_glow", isOn: Binding(
                        get: { appearance.fullscreenLyricsGlow }, set: { appearance.fullscreenLyricsGlow = $0 }
                    ))
                    .labelsHidden()
                    .accessibilityIdentifier("playback.fullscreenLyricsGlow")
                }
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.playback.artwork_crossfade", description: "settings.playback.artwork_crossfade_desc") {
                    Toggle("settings.playback.artwork_crossfade", isOn: Binding(
                        get: { appearance.artworkCrossfade }, set: { appearance.artworkCrossfade = $0 }
                    ))
                    .labelsHidden()
                    .disabled(model.snapshot.crossfadeSeconds == 0)
                    .accessibilityIdentifier("playback.fullscreenArtworkCrossfade")
                }
            }
        }
    }
}
