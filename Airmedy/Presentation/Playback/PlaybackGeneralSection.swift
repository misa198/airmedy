import SwiftUI

struct PlaybackGeneralSection: View {
    let model: PlaybackModel

    var body: some View {
        SettingsSection("settings.playback.general", symbol: "wrench") {
            PlaybackSettingCard {
                PlaybackSettingRow("settings.playback.prevent_sleep", description: "settings.playback.prevent_sleep_desc") {
                    Toggle("settings.playback.prevent_sleep", isOn: Binding(
                        get: { model.snapshot.preventSleep }, set: model.preventSleep
                    ))
                    .labelsHidden()
                    .accessibilityIdentifier("playback.preventSleep")
                }
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.playback.auto_advance_notifications", description: "settings.playback.auto_advance_notifications_desc") {
                    Toggle("settings.playback.auto_advance_notifications", isOn: Binding(
                        get: { model.snapshot.autoAdvanceNotifications }, set: model.autoAdvanceNotifications
                    )).labelsHidden()
                }
                PlaybackSettingDivider()
                PlaybackSettingRow("settings.playback.max_queue_size", description: "settings.playback.max_queue_size_desc") {
                    LiquidGlassSelect("settings.playback.max_queue_size", selection: Binding(
                        get: { model.snapshot.maxQueueSize }, set: model.maxQueueSize
                    ), options: [100, 500, 1000, 2000, 3000], identifier: "playback.maxQueueSize") { size, locale in
                        size.formatted(.number.locale(locale))
                    }
                    .frame(width: 120)
                }
            }
        }
    }
}
