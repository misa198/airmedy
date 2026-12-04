import SwiftUI

/// Root of the Settings tab. Each row pushes a section page onto the tab's stack.
struct SettingsView: View {
    @Environment(\.airmedyColors) private var colors

    var body: some View {
        ThemedList {
            Section {
                row(.appearance, symbol: "paintpalette")
                row(.sync, symbol: "arrow.triangle.2.circlepath")
                row(.playback, symbol: "hifispeaker")
                row(.integration, symbol: "powerplug")
                row(.about, symbol: "info.circle")
            }
        }
        .contentMargins(.top, 16, for: .scrollContent)
        .rootTabHeader(.settings)
        .navigationDestination(for: SettingsRoute.self) { route in
            route.destination
        }
        .accessibilityIdentifier("screen.settings")
    }

    private func row(_ route: SettingsRoute, symbol: String) -> some View {
        NavigationLink(value: route) {
            Label {
                Text(route.title)
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(colors.textMain)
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
