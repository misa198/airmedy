import SwiftUI

/// Playback options persisted in `PlaybackPreferences`; the player applies them live.
struct PlaybackSettingsView: View {
    @Environment(PlaybackPreferences.self) private var preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var preferences = preferences
        ThemedList {
            Section {
                NavigationLink(value: SettingsRoute.songTransition) {
                    Text(SettingsRoute.songTransition.title)
                }
                NavigationLink(value: SettingsRoute.volumeNormalization) {
                    Text(SettingsRoute.volumeNormalization.title)
                }
                NavigationLink(value: SettingsRoute.equalizer) {
                    Text(SettingsRoute.equalizer.title)
                }
                Toggle(isOn: $preferences.showQualityBadge) {
                    Text("playback_show_quality_badge")
                }
                Toggle(isOn: $preferences.keepScreenOnForLyrics) {
                    Text("playback_keep_screen_on_for_lyrics")
                }
                Toggle(isOn: $preferences.lyricsGlow) {
                    Text("lyrics_glow")
                }
            }

            Section {
                SettingsRadioList(options: [false, true], selection: $preferences.livingArtworkBackground) { living in
                    living ? Text("playback_background_living") : Text("playback_background_solid")
                }
            } header: {
                Text("playback_fullscreen_background")
            } footer: {
                Text(
                    localizedFormat(
                        "playback_background_helper",
                        String(localized: "playback_background_living"),
                        String(localized: "playback_background_solid")
                    )
                )
            }

            if preferences.livingArtworkBackground {
                Section {
                    SettingsRadioList(
                        options: LivingArtworkStyleOption.allCases,
                        selection: $preferences.livingArtworkStyle
                    ) { Text($0.title) }
                } header: {
                    Text("playback_living_style")
                } footer: {
                    Text("playback_living_style_helper")
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: preferences.livingArtworkBackground)
        .settingsPage(.playback)
    }
}

enum LivingArtworkStyleOption: String, CaseIterable, Identifiable {
    case mesh
    case blurred

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .mesh: "playback_living_style_mesh"
        case .blurred: "playback_living_style_blurred"
        }
    }
}

// MARK: - Song transition

struct SongTransitionSettingsView: View {
    @Environment(PlaybackPreferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        let duration = Binding(
            get: { Double(preferences.crossfadeDuration) },
            set: { preferences.crossfadeDuration = Int($0.rounded()) })
        ThemedList {
            Section {
                Toggle(isOn: $preferences.crossfadeEnabled) {
                    Text("playback_crossfade")
                }
            }

            if preferences.crossfadeEnabled {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(localizedFormat("playback_crossfade_duration_value", preferences.crossfadeDuration))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Slider(value: duration, in: 1...Double(PlaybackPreferences.crossfadeMaxSeconds), step: 1) {
                            Text("playback_crossfade")
                        }
                        HStack {
                            Text("playback_crossfade_minimum")
                            Spacer()
                            Text("playback_crossfade_maximum")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("playback_crossfade_duration")
                }

                Section {
                    Toggle(isOn: $preferences.blendArtworkDuringCrossfade) {
                        Text("playback_blend_artwork_during_crossfade")
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: preferences.crossfadeEnabled)
        .settingsPage(.songTransition)
    }
}

// MARK: - Volume normalization

struct VolumeNormalizationSettingsView: View {
    @Environment(PlaybackPreferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        let targetLoudness = Binding(
            get: { preferences.normalizationTargetLufs },
            set: { value in
                let rounded = value.rounded()
                guard rounded != preferences.normalizationTargetLufs else { return }
                preferences.normalizationTargetLufs = rounded
                UISelectionFeedbackGenerator().selectionChanged()
            })
        ThemedList {
            Section {
                Toggle(isOn: $preferences.normalizationEnabled) {
                    Text("playback_volume_normalization")
                }
                Toggle(isOn: $preferences.normalizationPreventClip) {
                    Text("playback_normalization_prevent_clip")
                }
                .disabled(!preferences.normalizationEnabled)

                if preferences.normalizationEnabled {
                    SettingsMenuPicker(
                        label: Text("playback_normalization_mode"),
                        options: NormalizationModeOption.allCases,
                        selection: $preferences.normalizationMode
                    ) { Text($0.title) }
                }
            }

            if preferences.normalizationEnabled {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(localizedFormat("playback_normalization_target_value", Int(preferences.normalizationTargetLufs)))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Slider(value: targetLoudness, in: -30 ... -5) {
                            Text("playback_normalization_target")
                        }
                        HStack {
                            Text("playback_normalization_target_minimum")
                            Spacer()
                            Text("playback_normalization_target_maximum")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("playback_normalization_target")
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: preferences.normalizationEnabled)
        .settingsPage(.volumeNormalization)
    }
}

// MARK: - Equalizer

struct EqualizerSettingsView: View {
    @Environment(PlaybackPreferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        ThemedList {
            Section {
                Toggle(isOn: $preferences.equalizerEnabled) {
                    Text("equalizer_enable")
                }
                SettingsMenuPicker(
                    label: Text("equalizer_preset"),
                    options: EqualizerCatalog.presets.map(\.key),
                    selection: $preferences.equalizerPresetKey
                ) { Text(verbatim: EqualizerCatalog.preset($0).name) }
            }

            Section {
                ForEach(EqualizerCatalog.frequencies.indices, id: \.self) { index in
                    bandRow(index)
                }
            } header: {
                Text("equalizer_bands")
            }
        }
        .settingsPage(.equalizer)
    }

    private func bandRow(_ index: Int) -> some View {
        let frequency = EqualizerCatalog.frequencies[index]
        let frequencyLabel = frequency < 1_000
            ? localizedFormat("equalizer_frequency_hz", frequency)
            : localizedFormat("equalizer_frequency_khz", frequency / 1_000)
        let gain = Binding(
            get: { preferences.equalizerGains[index] },
            set: { value in
                let normalized = EqualizerCatalog.normalize(value)
                guard normalized != preferences.equalizerGains[index] else { return }
                preferences.setEqualizerBand(index, gain: normalized)
                UISelectionFeedbackGenerator().selectionChanged()
            })

        return VStack(spacing: 4) {
            HStack {
                Text(frequencyLabel)
                Spacer()
                Text(localizedFormat("equalizer_gain_value", gain.wrappedValue))
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Slider(value: gain, in: -12...12) {
                Text(verbatim: "\(String(localized: "equalizer_enable")) \(frequencyLabel)")
            }
        }
    }
}

#Preview("Playback") {
    NavigationStack {
        PlaybackSettingsView()
            .navigationDestination(for: SettingsRoute.self) { $0.destination }
    }
    .environment(PlaybackPreferences(defaults: UserDefaults(suiteName: "preview.playback")!))
}

#Preview("Equalizer") {
    NavigationStack {
        EqualizerSettingsView()
    }
    .environment(PlaybackPreferences(defaults: UserDefaults(suiteName: "preview.playback")!))
}
