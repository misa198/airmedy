import SwiftUI

struct AppearanceSettingsView: View {
    @Environment(ThemePreferences.self) private var themePreferences

    var body: some View {
        @Bindable var themePreferences = themePreferences

        ThemedList {
            Section {
                SettingsMenuPicker(
                    label: Text("appearance_theme_title"),
                    options: ThemeMode.allCases,
                    selection: $themePreferences.themeMode
                ) { Text($0.title) }
                .accessibilityIdentifier("settings.appearance.theme")
            }
        }
        .settingsPage(.appearance)
    }
}

#Preview {
    let preferences = ThemePreferences(defaults: UserDefaults(suiteName: "preview.appearance")!)
    NavigationStack {
        AppearanceSettingsView()
    }
    .environment(preferences)
    .airmedyTheme(preferences.themeMode)
}
