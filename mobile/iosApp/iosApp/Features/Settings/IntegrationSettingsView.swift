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

struct LastFmSettingsView: View {
    @Environment(IOSLastFmService.self) private var lastFm
    @Environment(\.openURL) private var openURL

    var body: some View {
        ThemedList {
            SettingsHeroSection(
                title: Text("lastfm_title"),
                description: Text("lastfm_description")
            ) {
                if let url = lastFm.avatarURL {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill().frame(width: 40, height: 40).clipShape(Circle())
                        } else {
                            SettingsHeroSymbol(systemName: "waveform")
                        }
                    }
                } else {
                    SettingsHeroSymbol(systemName: "waveform")
                }
            }

            Section {
                if let username = lastFm.username {
                    Text(localizedFormat("lastfm_connected_as", username))
                    Button("lastfm_disconnect", role: .destructive) {
                        Task { await lastFm.disconnect() }
                    }
                    .disabled(lastFm.working)
                } else {
                    Button("lastfm_connect") {
                        guard let url = lastFm.beginAuthorization() else { return }
                        openURL(url) { accepted in
                            if !accepted { lastFm.authorizationOpenFailed() }
                        }
                    }
                    .disabled(lastFm.working || !lastFm.configured)
                }
                if lastFm.working {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
                if !lastFm.configured {
                    Text("lastfm_not_configured").foregroundStyle(.secondary)
                }
                if lastFm.failed {
                    Text("lastfm_failure").foregroundStyle(.secondary)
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
    .environment(IOSLastFmService(client: LastFmClient(apiKey: "", secret: ""), store: LastFmSessionStore()))
}
