import SwiftUI

/// Settings › Integrations: Last.fm scrobbling, lyrics sources and provider plugins.
struct IntegrationsSettingsView: View {
    @State private var model: LastFmSettingsModel
    private let lyricsPlugins: LyricsPluginService?
    private let lyrics: LyricsService?
    private let artistArtworkPlugins: ArtistArtworkPluginService?

    init(service: LastFmService, lyricsPlugins: LyricsPluginService? = nil, lyrics: LyricsService? = nil,
         artistArtworkPlugins: ArtistArtworkPluginService? = nil) {
        _model = State(initialValue: LastFmSettingsModel(service: service))
        self.lyricsPlugins = lyricsPlugins
        self.lyrics = lyrics
        self.artistArtworkPlugins = artistArtworkPlugins
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                SettingsSection("settings.integrations.scrobbling", symbol: "archivebox") {
                    PlaybackSettingCard { LastFmAccountRow(model: model) }
                }
                if lyrics != nil || lyricsPlugins != nil {
                    SettingsSection("settings.integrations.lyrics", symbol: "quote.bubble") {
                        if let lyrics { LocalLyricsSettingsSection(service: lyrics) }
                        if let lyricsPlugins { LyricsPluginsSettingsSection(service: lyricsPlugins) }
                    }
                }
                if let artistArtworkPlugins {
                    SettingsSection("settings.integrations.artist_artwork", symbol: "person.crop.rectangle") {
                        ArtistArtworkPluginsSettingsSection(service: artistArtworkPlugins)
                    }
                }
            }
            .settingsPageLayout()
        }
        .task { await model.observe() }
        .alert("settings.lastfm.error.title", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) {
            Button("common.close") { model.error = nil }
        } message: { Text(model.error?.localizedDescription ?? "") }
    }
}

private struct LastFmAccountRow: View {
    /// Last.fm brand red, used only for the service badge as on desktop.
    private static let brand = Color(red: 0xD3 / 255, green: 0x1F / 255, blue: 0x27 / 255)

    @Environment(\.themePalette) private var palette
    @Environment(\.openURL) private var openURL
    let model: LastFmSettingsModel

    private var status: LastFmStatus { model.status }

    var body: some View {
        HStack(spacing: 16) {
            badge
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "Last.fm").font(.system(size: 14, weight: .semibold))
                description
                if let failure = status.failure { failureView(failure) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.lastfm")
    }

    @ViewBuilder private var badge: some View {
        if status.isConnected, let url = status.avatarURL {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                palette.text.opacity(0.04)
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.text.opacity(0.06)))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "music.note")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(Self.brand, in: RoundedRectangle(cornerRadius: 5))
                    .offset(x: 4, y: 4)
            }
            .accessibilityHidden(true)
        } else {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 18))
                .foregroundStyle(Self.brand)
                .frame(width: 36, height: 36)
                .background(Self.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var description: some View {
        Group {
            if status.isConnected {
                HStack(spacing: 4) {
                    Text("settings.lastfm.connected_as")
                    Text(verbatim: status.username).bold().foregroundStyle(palette.text)
                }
            } else {
                Text("settings.lastfm.scrobble_desc")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(palette.muted)
        .accessibilityIdentifier("settings.lastfm.status")
    }

    private func failureView(_ failure: LastFmStatus.Failure) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            switch failure {
            case .notConfigured: Text("settings.lastfm.error.not_configured")
            case .unexpectedCallback: Text("settings.lastfm.error.unexpected_callback")
            case .service(let message):
                Text("settings.lastfm.error.failed")
                if !message.isEmpty { Text(verbatim: message) }
            }
            Button("common.close", systemImage: "xmark") { model.dismissFailure() }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
        }
        .font(.system(size: 12))
        .foregroundStyle(.red)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.lastfm.failure")
    }

    @ViewBuilder private var action: some View {
        switch status.phase {
        case .connected:
            Button("settings.lastfm.disconnect") { model.disconnect() }
                .buttonStyle(SettingsActionStyle())
                .disabled(model.pending)
                .accessibilityIdentifier("settings.lastfm.disconnect")
        case .disconnected, .authorizing, .completing:
            // Desktop keeps "Connecting…" until the callback; here the button stays usable while
            // waiting for the browser so an abandoned flow can be restarted.
            Button(status.phase == .disconnected ? "settings.lastfm.connect" : "settings.lastfm.connecting") {
                Task {
                    guard let url = await model.connect() else { return }
                    openURL(url) { accepted in if !accepted { model.abandonAuthorization() } }
                }
            }
            .buttonStyle(SettingsActionStyle())
            .disabled(!status.isLoaded || status.phase == .completing)
            .accessibilityIdentifier("settings.lastfm.connect")
        }
    }
}
