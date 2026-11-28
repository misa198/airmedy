import SwiftUI

struct PlaybackTransitionSection: View {
    let model: PlaybackModel
    @Environment(\.themePalette) private var palette
    @State private var lastCrossfadeSeconds = PlaybackModel.defaultCrossfadeSeconds

    var body: some View {
        SettingsSection("settings.playback.song_transition", symbol: "circle.hexagongrid") {
            PlaybackSettingCard {
                PlaybackSettingRow("settings.playback.crossfade", description: "settings.playback.crossfade_desc") {
                    Toggle("settings.playback.crossfade", isOn: Binding(
                        get: { model.snapshot.crossfadeSeconds > 0 },
                        set: { enabled in
                            if model.snapshot.crossfadeSeconds > 0 { lastCrossfadeSeconds = model.snapshot.crossfadeSeconds }
                            model.crossfade(enabled ? lastCrossfadeSeconds : 0)
                        }
                    ))
                    .labelsHidden()
                    .accessibilityIdentifier("playback.crossfade")
                }
                PlaybackSettingDivider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("settings.playback.crossfade_duration").fontWeight(.semibold)
                        Spacer()
                        Text("\(model.snapshot.crossfadeSeconds > 0 ? model.snapshot.crossfadeSeconds : lastCrossfadeSeconds) s")
                            .monospacedDigit().fontWeight(.semibold)
                    }
                    HStack(spacing: 12) {
                        Text("1")
                        Slider(value: Binding(
                            get: { Double(model.snapshot.crossfadeSeconds > 0 ? model.snapshot.crossfadeSeconds : lastCrossfadeSeconds) },
                            set: { lastCrossfadeSeconds = Int($0.rounded()); model.crossfade(lastCrossfadeSeconds) }
                        ), in: 1...12, step: 1) {
                            Text("settings.playback.crossfade_duration")
                        }
                        .labelsHidden()
                        .disabled(model.snapshot.crossfadeSeconds == 0)
                        .accessibilityLabel(Text("settings.playback.crossfade_duration"))
                        Text("12")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                }
                .padding(20)
            }
        }
    }
}
