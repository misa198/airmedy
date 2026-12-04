import Foundation
import Observation

struct EqualizerPreset: Identifiable, Equatable, Sendable {
    let key: String
    let name: String
    let gains: [Double]
    var id: String { key }
}

enum EqualizerCatalog {
    /// Band centers in Hz, matching the desktop and Android equalizers.
    static let frequencies = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

    /// Desktop preset catalog. Keep keys, order, and curves in sync with Android's `EqualizerPresets`.
    static let presets: [EqualizerPreset] = [
        EqualizerPreset(key: "flat", name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(key: "classical", name: "Classical", gains: [0, 0, 0, 0, 0, 0, -7, -7, -7, -9.5]),
        EqualizerPreset(key: "club", name: "Club", gains: [0, 0, 8, 5.5, 5.5, 5.5, 3, 0, 0, 0]),
        EqualizerPreset(key: "dance", name: "Dance", gains: [9.5, 7, 2.5, 0, 0, -5.5, -7, -7, 0, 0]),
        EqualizerPreset(key: "full_bass", name: "Full Bass", gains: [-8, 9.5, 9.5, 5.5, 1.5, -4, -8, -10.5, -11, -11]),
        EqualizerPreset(key: "full_treble", name: "Full Treble", gains: [-9.5, -9.5, -9.5, -4, 2.5, 11, 12, 12, 12, 12]),
        EqualizerPreset(key: "full_bass_treble", name: "Full Bass & Treble", gains: [7, 5.5, 0, -7, -5, 1.5, 8, 11, 12, 12]),
        EqualizerPreset(key: "headphones", name: "Headphones", gains: [5, 11, 5.5, -3, -2.5, 1.5, 5, 9.5, 12, 12]),
        EqualizerPreset(key: "large_hall", name: "Large Hall", gains: [10.5, 10.5, 5.5, 5.5, 0, -5, -5, -5, 0, 0]),
        EqualizerPreset(key: "live", name: "Live", gains: [-5, 0, 4, 5.5, 5.5, 5.5, 4, 2.5, 2.5, 2.5]),
        EqualizerPreset(key: "party", name: "Party", gains: [7, 7, 0, 0, 0, 0, 0, 0, 7, 7]),
        EqualizerPreset(key: "pop", name: "Pop", gains: [-1.5, 5, 7, 8, 5.5, 0, -2.5, -2.5, -1.5, -1.5]),
        EqualizerPreset(key: "reggae", name: "Reggae", gains: [0, 0, 0, -5.5, 0, 6.5, 6.5, 0, 0, 0]),
        EqualizerPreset(key: "rock", name: "Rock", gains: [8, 5, -5.5, -8, -3, 4, 9, 11, 11, 11]),
        EqualizerPreset(key: "jazz", name: "Jazz", gains: [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        EqualizerPreset(key: "hip_hop", name: "Hip-Hop", gains: [5, 4, 3, 1, -1, -1, 0, -1, 1, 2]),
        EqualizerPreset(key: "ska", name: "Ska", gains: [-2.5, -5, -4, 0, 4, 5.5, 9, 9.5, 11, 9.5]),
        EqualizerPreset(key: "soft", name: "Soft", gains: [5, 1.5, 0, -2.5, 0, 4, 8, 9.5, 11, 12]),
        EqualizerPreset(key: "soft_rock", name: "Soft Rock", gains: [4, 4, 2.5, 0, -4, -5.5, -3, 0, 2.5, 9]),
        EqualizerPreset(key: "techno", name: "Techno", gains: [8, 5.5, 0, -5.5, -5, 0, 8, 9.5, 9.5, 9]),
        EqualizerPreset(key: "bass_booster", name: "Bass Booster", gains: [5.5, 4.5, 3, 1.5, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(key: "treble_booster", name: "Treble Booster", gains: [0, 0, 0, 0, 0, 0, 1.5, 3, 4.5, 5.5]),
        EqualizerPreset(key: "acoustic_vocal", name: "Acoustic / Vocal", gains: [2.5, 1.5, 0.5, 0, 1, 2, 2.5, 2, 1.5, 1]),
        EqualizerPreset(key: "electronic_dance", name: "Electronic / Dance", gains: [4.5, 3.5, 1.5, -0.5, -1.5, 0, 1.5, 2.5, 3.5, 4]),
        EqualizerPreset(key: "rnb_soul", name: "R&B / Soul", gains: [4.5, 3.5, 1.5, 0, 1, 1.5, 2, 1.5, 2.5, 3]),
        EqualizerPreset(key: "vocal_booster", name: "Vocal Booster", gains: [-2, -1, 0, 1, 2, 3, 2.5, 1.5, 1, 0]),
        EqualizerPreset(key: "loudness", name: "Loudness", gains: [5, 3.5, 1.5, 0, -1, 0, 1, 2, 3.5, 4.5]),
        EqualizerPreset(key: "spoken_word_podcast", name: "Spoken Word / Podcast", gains: [-3, -2, -1, 1, 2.5, 3.5, 3, 2, 1, 0]),
        EqualizerPreset(key: "harman_target", name: "Harman Target", gains: [3.5, 3, 1.5, 0, 0, 0.5, 1.5, 2.5, 3.5, 4]),
        EqualizerPreset(key: "sony_excited", name: "Sony Excited", gains: [4, 3, 1, 0, 0, 1, 2, 3, 4, 5]),
        EqualizerPreset(key: "sony_mellow", name: "Sony Mellow", gains: [2, 1.5, 1, 0, -1, -1, 0, 1, 1.5, 2]),
    ]

    static func preset(_ key: String) -> EqualizerPreset { presets.first { $0.key == key } ?? presets[0] }

    /// Clamps to ±12 dB in 0.5 dB steps, as the desktop stores gains.
    static func normalize(_ gain: Double) -> Double {
        let value = (min(max(gain, -12), 12) * 2).rounded() / 2
        return value == 0 ? 0 : value
    }
}

enum NormalizationModeOption: String, CaseIterable, Identifiable, Sendable {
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

/// Everything the playback service needs from user preferences, as one value.
struct PlaybackSettings: Equatable, Sendable {
    /// 0 disables crossfade; transitions are then gapless.
    var crossfadeSeconds = 0
    var blendArtworkDuringCrossfade = true
    var equalizerEnabled = false
    var equalizerGains = EqualizerCatalog.presets[0].gains
    var normalizationEnabled = false
    var normalizationMode = NormalizationModeOption.track
    var normalizationTargetLufs = -14.0
    var normalizationPreventClip = true
}

/// Persistent playback options, kept apart from the resumable queue session.
/// Each change is saved immediately and pushed to the playback service.
@MainActor
@Observable
final class PlaybackPreferences {
    static let crossfadeMaxSeconds = 12
    static let crossfadeDefaultSeconds = 4

    var crossfadeSeconds: Int { didSet { save() } }
    var lastEnabledCrossfadeSeconds: Int { didSet { save() } }
    var blendArtworkDuringCrossfade: Bool { didSet { save() } }
    var showQualityBadge: Bool { didSet { save() } }
    var keepScreenOnForLyrics: Bool { didSet { save() } }
    var lyricsGlow: Bool { didSet { save() } }
    var livingArtworkBackground: Bool { didSet { save() } }
    var livingArtworkStyle: LivingArtworkStyleOption { didSet { save() } }
    var equalizerEnabled: Bool { didSet { save() } }
    var equalizerPresetKey: String { didSet { save() } }
    /// Gains edited away from a built-in preset's defaults, by preset key.
    var equalizerEdits: [String: [Double]] { didSet { save() } }
    var normalizationEnabled: Bool { didSet { save() } }
    var normalizationMode: NormalizationModeOption { didSet { save() } }
    var normalizationTargetLufs: Double { didSet { save() } }
    var normalizationPreventClip: Bool { didSet { save() } }

    @ObservationIgnored var onChange: ((PlaybackSettings) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var loading = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: Key, _ fallback: Bool) -> Bool { defaults.object(forKey: key.rawValue) as? Bool ?? fallback }
        crossfadeSeconds = min(max(defaults.integer(forKey: Key.crossfadeSeconds.rawValue), 0), Self.crossfadeMaxSeconds)
        let lastEnabled = defaults.object(forKey: Key.lastEnabledCrossfadeSeconds.rawValue) as? Int ?? Self.crossfadeDefaultSeconds
        lastEnabledCrossfadeSeconds = min(max(lastEnabled, 1), Self.crossfadeMaxSeconds)
        blendArtworkDuringCrossfade = bool(.blendArtwork, true)
        showQualityBadge = bool(.showQualityBadge, true)
        keepScreenOnForLyrics = bool(.keepScreenOnForLyrics, false)
        lyricsGlow = bool(.lyricsGlow, true)
        livingArtworkBackground = bool(.livingArtworkBackground, true)
        livingArtworkStyle = defaults.string(forKey: Key.livingArtworkStyle.rawValue)
            .flatMap(LivingArtworkStyleOption.init(rawValue:)) ?? .mesh
        equalizerEnabled = bool(.equalizerEnabled, false)
        let preset = defaults.string(forKey: Key.equalizerPreset.rawValue) ?? "flat"
        equalizerPresetKey = EqualizerCatalog.presets.contains { $0.key == preset } ? preset : "flat"
        let edits = defaults.dictionary(forKey: Key.equalizerEdits.rawValue) as? [String: [Double]] ?? [:]
        equalizerEdits = edits.filter { key, gains in
            gains.count == EqualizerCatalog.frequencies.count && EqualizerCatalog.presets.contains { $0.key == key }
        }
        normalizationEnabled = bool(.normalizationEnabled, false)
        normalizationMode = defaults.string(forKey: Key.normalizationMode.rawValue)
            .flatMap(NormalizationModeOption.init(rawValue:)) ?? .track
        let target = defaults.object(forKey: Key.normalizationTarget.rawValue) as? Double ?? -14
        normalizationTargetLufs = min(max(target, -30), -5)
        normalizationPreventClip = bool(.normalizationPreventClip, true)
        loading = false
    }

    var crossfadeEnabled: Bool {
        get { crossfadeSeconds > 0 }
        set { crossfadeSeconds = newValue ? lastEnabledCrossfadeSeconds : 0 }
    }

    /// The slider value; editing it while crossfade is on changes the active duration.
    var crossfadeDuration: Int {
        get { crossfadeSeconds > 0 ? crossfadeSeconds : lastEnabledCrossfadeSeconds }
        set {
            let value = min(max(newValue, 1), Self.crossfadeMaxSeconds)
            lastEnabledCrossfadeSeconds = value
            if crossfadeSeconds > 0 { crossfadeSeconds = value }
        }
    }

    var equalizerGains: [Double] {
        equalizerEdits[equalizerPresetKey] ?? EqualizerCatalog.preset(equalizerPresetKey).gains
    }

    func setEqualizerBand(_ index: Int, gain: Double) {
        guard EqualizerCatalog.frequencies.indices.contains(index) else { return }
        var gains = equalizerGains
        gains[index] = EqualizerCatalog.normalize(gain)
        equalizerEdits[equalizerPresetKey] = gains
    }

    func resetEqualizerPreset() {
        equalizerEdits[equalizerPresetKey] = nil
    }

    var settings: PlaybackSettings {
        PlaybackSettings(
            crossfadeSeconds: crossfadeSeconds,
            blendArtworkDuringCrossfade: blendArtworkDuringCrossfade,
            equalizerEnabled: equalizerEnabled,
            equalizerGains: equalizerGains,
            normalizationEnabled: normalizationEnabled,
            normalizationMode: normalizationMode,
            normalizationTargetLufs: normalizationTargetLufs,
            normalizationPreventClip: normalizationPreventClip)
    }

    /// Loudness normalization needs analysis from the desktop; without any it turns itself off.
    func disableNormalization() {
        if normalizationEnabled { normalizationEnabled = false }
    }

    private func save() {
        guard !loading else { return }
        defaults.set(crossfadeSeconds, forKey: Key.crossfadeSeconds.rawValue)
        defaults.set(lastEnabledCrossfadeSeconds, forKey: Key.lastEnabledCrossfadeSeconds.rawValue)
        defaults.set(blendArtworkDuringCrossfade, forKey: Key.blendArtwork.rawValue)
        defaults.set(showQualityBadge, forKey: Key.showQualityBadge.rawValue)
        defaults.set(keepScreenOnForLyrics, forKey: Key.keepScreenOnForLyrics.rawValue)
        defaults.set(lyricsGlow, forKey: Key.lyricsGlow.rawValue)
        defaults.set(livingArtworkBackground, forKey: Key.livingArtworkBackground.rawValue)
        defaults.set(livingArtworkStyle.rawValue, forKey: Key.livingArtworkStyle.rawValue)
        defaults.set(equalizerEnabled, forKey: Key.equalizerEnabled.rawValue)
        defaults.set(equalizerPresetKey, forKey: Key.equalizerPreset.rawValue)
        defaults.set(equalizerEdits, forKey: Key.equalizerEdits.rawValue)
        defaults.set(normalizationEnabled, forKey: Key.normalizationEnabled.rawValue)
        defaults.set(normalizationMode.rawValue, forKey: Key.normalizationMode.rawValue)
        defaults.set(normalizationTargetLufs, forKey: Key.normalizationTarget.rawValue)
        defaults.set(normalizationPreventClip, forKey: Key.normalizationPreventClip.rawValue)
        onChange?(settings)
    }

    private enum Key: String {
        case crossfadeSeconds = "playback.crossfade_seconds"
        case lastEnabledCrossfadeSeconds = "playback.last_enabled_crossfade_seconds"
        case blendArtwork = "playback.blend_artwork_during_crossfade"
        case showQualityBadge = "playback.show_fullscreen_quality_badge"
        case keepScreenOnForLyrics = "playback.keep_screen_on_for_lyrics"
        case lyricsGlow = "playback.lyrics_glow"
        case livingArtworkBackground = "playback.living_artwork_background"
        case livingArtworkStyle = "playback.living_artwork_style"
        case equalizerEnabled = "playback.equalizer_enabled"
        case equalizerPreset = "playback.equalizer_preset"
        case equalizerEdits = "playback.equalizer_profile_edits"
        case normalizationEnabled = "playback.normalization_enabled"
        case normalizationMode = "playback.normalization_mode"
        case normalizationTarget = "playback.normalization_target_lufs"
        case normalizationPreventClip = "playback.normalization_prevent_clip"
    }
}
