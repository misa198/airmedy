import SwiftUI

/// UI only: every value below is local state until playback preferences are wired up.
struct PlaybackSettingsView: View {
    @State private var showQualityBadge = true
    @State private var keepScreenOnForLyrics = false
    @State private var lyricsGlow = true
    @State private var livingArtworkBackground = true
    @State private var livingArtworkStyle: LivingArtworkStyleOption = .mesh

    var body: some View {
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
                Toggle(isOn: $showQualityBadge) {
                    Text("playback_show_quality_badge")
                }
                Toggle(isOn: $keepScreenOnForLyrics) {
                    Text("playback_keep_screen_on_for_lyrics")
                }
                Toggle(isOn: $lyricsGlow) {
                    Text("lyrics_glow")
                }
            }

            Section {
                SettingsRadioList(options: [false, true], selection: $livingArtworkBackground) { living in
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

            if livingArtworkBackground {
                Section {
                    SettingsRadioList(
                        options: LivingArtworkStyleOption.allCases,
                        selection: $livingArtworkStyle
                    ) { Text($0.title) }
                } header: {
                    Text("playback_living_style")
                } footer: {
                    Text("playback_living_style_helper")
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: livingArtworkBackground)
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
    @State private var crossfadeEnabled = false
    @State private var crossfadeSeconds = 6.0
    @State private var blendArtwork = true

    var body: some View {
        ThemedList {
            Section {
                Toggle(isOn: $crossfadeEnabled) {
                    Text("playback_crossfade")
                }
            }

            if crossfadeEnabled {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(localizedFormat("playback_crossfade_duration_value", Int(crossfadeSeconds)))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Slider(value: $crossfadeSeconds, in: 1...12, step: 1) {
                            Text("playback_crossfade")
                        } minimumValueLabel: {
                            Text("playback_crossfade_minimum")
                        } maximumValueLabel: {
                            Text("playback_crossfade_maximum")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("playback_crossfade_duration")
                }

                Section {
                    Toggle(isOn: $blendArtwork) {
                        Text("playback_blend_artwork_during_crossfade")
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: crossfadeEnabled)
        .settingsPage(.songTransition)
    }
}

// MARK: - Volume normalization

enum NormalizationModeOption: String, CaseIterable, Identifiable {
    case track
    case album

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .track: "playback_normalization_mode_track"
        case .album: "playback_normalization_mode_album"
        }
    }
}

struct VolumeNormalizationSettingsView: View {
    @State private var enabled = false
    @State private var preventClip = true
    @State private var mode: NormalizationModeOption = .track
    @State private var targetLufs = -14.0

    var body: some View {
        ThemedList {
            Section {
                Toggle(isOn: $enabled) {
                    Text("playback_volume_normalization")
                }
                Toggle(isOn: $preventClip) {
                    Text("playback_normalization_prevent_clip")
                }
                .disabled(!enabled)

                if enabled {
                    SettingsMenuPicker(
                        label: Text("playback_normalization_mode"),
                        options: NormalizationModeOption.allCases,
                        selection: $mode
                    ) { Text($0.title) }
                }
            }

            if enabled {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(localizedFormat("playback_normalization_target_value", Int(targetLufs)))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Slider(value: $targetLufs, in: -30 ... -5, step: 1) {
                            Text("playback_normalization_target")
                        } minimumValueLabel: {
                            Text("playback_normalization_target_minimum")
                        } maximumValueLabel: {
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
        .animation(.easeInOut(duration: 0.25), value: enabled)
        .settingsPage(.volumeNormalization)
    }
}

// MARK: - Equalizer

struct EqualizerSettingsView: View {
    /// Band centers in Hz, matching Android's `EqualizerFrequenciesHz`.
    private static let frequenciesHz = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

    /// Display names of the desktop preset catalog. Names are not localized.
    private static let presets = [
        "Flat", "Classical", "Club", "Dance", "Full Bass", "Full Treble", "Full Bass & Treble",
        "Headphones", "Large Hall", "Live", "Party", "Pop", "Reggae", "Rock", "Jazz", "Hip-Hop",
        "Ska", "Soft", "Soft Rock", "Techno", "Bass Booster", "Treble Booster", "Acoustic / Vocal",
        "Electronic / Dance", "R&B / Soul", "Vocal Booster", "Loudness", "Spoken Word / Podcast",
        "Harman Target", "Sony Excited", "Sony Mellow",
    ]

    @State private var enabled = false
    @State private var preset = presets[0]
    @State private var gains = Array(repeating: 0.0, count: frequenciesHz.count)

    var body: some View {
        ThemedList {
            Section {
                Toggle(isOn: $enabled) {
                    Text("equalizer_enable")
                }
                SettingsMenuPicker(
                    label: Text("equalizer_preset"),
                    options: Self.presets,
                    selection: $preset
                ) { Text(verbatim: $0) }
            }

            Section {
                ForEach(Self.frequenciesHz.indices, id: \.self) { index in
                    bandRow(index)
                }
            } header: {
                Text("equalizer_bands")
            }
        }
        .settingsPage(.equalizer)
    }

    private func bandRow(_ index: Int) -> some View {
        let frequency = Self.frequenciesHz[index]
        let frequencyLabel = frequency < 1_000
            ? localizedFormat("equalizer_frequency_hz", frequency)
            : localizedFormat("equalizer_frequency_khz", frequency / 1_000)

        return VStack(spacing: 4) {
            HStack {
                Text(frequencyLabel)
                Spacer()
                Text(localizedFormat("equalizer_gain_value", gains[index]))
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Slider(value: $gains[index], in: -12...12, step: 0.5) {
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
}

#Preview("Equalizer") {
    NavigationStack {
        EqualizerSettingsView()
    }
}
