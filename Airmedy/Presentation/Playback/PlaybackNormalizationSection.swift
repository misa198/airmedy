import SwiftUI

struct PlaybackNormalizationSection: View {
    let model: PlaybackModel
    @Environment(\.themePalette) private var palette
    private let lufsMarks: [(value: Double, label: LocalizedStringKey)] = [
        (-20, "settings.normalization.mark_quiet"),
        (-14, "settings.normalization.mark_balanced"),
        (-10, "settings.normalization.mark_loud"),
        (-8, "settings.normalization.mark_very_loud")
    ]

    var body: some View {
        SettingsSection("settings.normalization.title", symbol: "speaker.wave.3") {
            PlaybackSettingCard {
                if !model.snapshot.analysisEnabled {
                    Text("analysis.requires_enable")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }
                PlaybackSettingRow("settings.normalization.enable", description: "settings.normalization.enable_desc") {
                    Toggle("settings.normalization.enable", isOn: Binding(
                        get: { model.snapshot.normalizationEnabled }, set: model.normalizationEnabled
                    ))
                    .labelsHidden()
                    .disabled(!model.snapshot.analysisEnabled)
                    .accessibilityIdentifier("playback.normalization")
                }
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.normalization.mode", description: "settings.normalization.mode_desc") {
                    LiquidGlassSelect("settings.normalization.mode", selection: Binding(
                        get: { model.snapshot.normalizationMode }, set: model.normalizationMode
                    ), options: [.track, .album], identifier: "normalization.mode") { mode, locale in
                        let key: String.LocalizationValue = mode == .track
                            ? "settings.normalization.track_mode" : "settings.normalization.album_mode"
                        return String(localized: LocalizedStringResource(key, locale: locale))
                    }
                    .frame(width: 160, alignment: .trailing)
                    .disabled(!model.snapshot.normalizationEnabled || !model.snapshot.analysisEnabled)
                }
                PlaybackSettingDivider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("settings.normalization.target_lufs").fontWeight(.semibold)
                        Spacer()
                        Text("\(Int(model.snapshot.normalizationTarget)) LUFS")
                            .monospacedDigit().fontWeight(.semibold)
                    }
                    HStack(spacing: 12) {
                        Text("-24")
                        VStack(spacing: 4) {
                            Slider(value: Binding(
                                get: { min(-6, max(-24, model.snapshot.normalizationTarget)) },
                                set: model.normalizationTarget
                            ), in: -24 ... -6, step: 1) {
                                Text("settings.normalization.target_lufs")
                            }
                            .labelsHidden()
                            .accessibilityLabel(Text("settings.normalization.target_lufs"))
                            GeometryReader { geometry in
                                ForEach(lufsMarks.indices, id: \.self) { index in
                                    VStack(spacing: 2) {
                                        palette.text.opacity(0.2).frame(width: 1, height: 6)
                                        Text(lufsMarks[index].label)
                                            .font(.system(size: 10))
                                            .fixedSize()
                                    }
                                    .position(x: 9 + (geometry.size.width - 18) * CGFloat((lufsMarks[index].value + 24) / 18),
                                              y: 13)
                                }
                            }
                            .frame(height: 28)
                            .accessibilityHidden(true)
                        }
                        Text("-6")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                }
                .padding(20)
                .disabled(!model.snapshot.normalizationEnabled || !model.snapshot.analysisEnabled)
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.normalization.prevent_clip", description: "settings.normalization.prevent_clip_desc") {
                    Toggle("settings.normalization.prevent_clip", isOn: Binding(
                        get: { model.snapshot.normalizationPreventClip }, set: model.normalizationPreventClip
                    ))
                    .labelsHidden()
                    .disabled(!model.snapshot.normalizationEnabled || !model.snapshot.analysisEnabled)
                }
            }
        }
    }
}
