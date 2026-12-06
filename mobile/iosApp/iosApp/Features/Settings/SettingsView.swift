import SwiftUI

/// Root of the Settings tab. Each row pushes a section page onto the tab's stack.
struct SettingsView: View {
    var body: some View {
        ThemedList {
            Section {
                row(.appearance, symbol: "paintpalette", tint: AirmedyColors.SettingsIconTint.appearance)
                row(.sync, symbol: "arrow.triangle.2.circlepath", tint: AirmedyColors.SettingsIconTint.sync)
                row(.playback, symbol: "hifispeaker", tint: AirmedyColors.SettingsIconTint.playback)
                row(.integration, symbol: "puzzlepiece.extension", tint: AirmedyColors.SettingsIconTint.integration)
                row(.about, symbol: "info.circle", tint: AirmedyColors.SettingsIconTint.about)
            }
        }
        .settingsListTopMargin()
        .rootTabHeader(.settings)
        .navigationDestination(for: SettingsRoute.self) { route in
            route.destination
        }
        .accessibilityIdentifier("screen.settings")
    }

    private func row(_ route: SettingsRoute, symbol: String, tint: Color) -> some View {
        NavigationLink(value: route) {
            Label {
                Text(route.title)
            } icon: {
                SettingsIcon(systemName: symbol, tint: tint)
            }
        }
        .accessibilityIdentifier("settings.\(route.rawValue)")
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
    .environment(ThemePreferences())
    .airmedyTheme(.system)
}
