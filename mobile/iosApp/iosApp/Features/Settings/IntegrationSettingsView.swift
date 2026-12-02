import SwiftUI

struct IntegrationSettingsView: View {
    var body: some View {
        ThemedList {
            Section {
                NavigationLink(value: SettingsRoute.lastFm) {
                    Text(SettingsRoute.lastFm.title)
                }
                NavigationLink(value: SettingsRoute.lyrics) {
                    Text(SettingsRoute.lyrics.title)
                }
            }
        }
        .settingsPage(.integration)
    }
}

// MARK: - Last.fm

/// UI only: shows the disconnected state until Last.fm auth is implemented.
struct LastFmSettingsView: View {
    var body: some View {
        ThemedList {
            SettingsHeroSection(
                title: Text("lastfm_title"),
                description: Text("lastfm_description")
            ) {
                SettingsHeroSymbol(systemName: "waveform")
            }

            Section {
                Button {
                    // Connect flow not implemented yet.
                } label: {
                    Text("lastfm_connect")
                }
            }
        }
        .settingsPage(.lastFm)
    }
}

#Preview("Last.fm") {
    NavigationStack {
        LastFmSettingsView()
    }
}
