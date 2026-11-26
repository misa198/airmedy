import SwiftUI

struct GeneralSettingsView: View {
    let appearance: AppearanceState
    @Environment(TrayPreferences.self) private var tray: TrayPreferences?
    @Environment(AppUpdates.self) private var updates: AppUpdates?

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                AppearanceSettingsSection(appearance: appearance)
                if let tray { TraySettingsSection(preferences: tray) }
                SettingsSection("settings.updates.title", symbol: "arrow.clockwise") {
                    PlaybackSettingCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("settings.updates.automatic", isOn: Binding(
                                get: { updates?.automaticallyChecks ?? false },
                                set: { updates?.setAutomaticallyChecks($0) }
                            ))
                            .toggleStyle(.switch)
                            .disabled(updates?.isAvailable != true)
                            .accessibilityIdentifier("updates.automatic")
                            if updates?.isAvailable != true {
                                Text("settings.updates.unavailable")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(20)
                    }
                }
            }
            .settingsPageLayout()
        }
    }
}
