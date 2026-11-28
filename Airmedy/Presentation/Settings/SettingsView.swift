import SwiftUI

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, library, integrations, playback, mobileDevices = "mobile_devices", about

    var id: Self { self }
    var titleKey: String { "settings.categories.\(rawValue)" }
    var title: LocalizedStringKey { LocalizedStringKey(titleKey) }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .library: "folder"
        case .integrations: "square.grid.2x2"
        case .playback: "play"
        case .mobileDevices: "iphone"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    let library: LibraryService?
    let analysis: AnalysisService?
    let player: PlaybackModel?
    var lastFm: LastFmService? = nil
    var lyricsPlugins: LyricsPluginService? = nil
    let lyrics: LyricsService?
    let artistArtworkPlugins: ArtistArtworkPluginService?
    var pairing: PairingService? = nil
    var mobileSync: MobileLibrarySyncService? = nil
    var playlists: PlaylistService? = nil
    let dataDirectory: URL?
    @Environment(\.themePalette) private var palette
    @Environment(AppearanceState.self) private var appearance
    @State private var selection: SettingsCategory

    init(library: LibraryService?, analysis: AnalysisService?, player: PlaybackModel?,
         lastFm: LastFmService? = nil, lyricsPlugins: LyricsPluginService? = nil, lyrics: LyricsService? = nil,
         artistArtworkPlugins: ArtistArtworkPluginService? = nil, pairing: PairingService? = nil, mobileSync: MobileLibrarySyncService? = nil, playlists: PlaylistService? = nil,
         dataDirectory: URL? = nil, initialCategory: SettingsCategory = .general) {
        self.pairing = pairing
        self.mobileSync = mobileSync
        self.playlists = playlists
        self.library = library
        self.analysis = analysis
        self.player = player
        self.lastFm = lastFm
        self.lyricsPlugins = lyricsPlugins
        self.lyrics = lyrics
        self.artistArtworkPlugins = artistArtworkPlugins
        self.dataDirectory = dataDirectory
        _selection = State(initialValue: initialCategory)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 24) {
                Text("sidebar.settings")
                    .font(.system(size: 24, weight: .bold))
                    .padding(.horizontal, 8)
                    .accessibilityIdentifier("navigation.title")

                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(SettingsCategory.allCases) { category in
                            Button {
                                selection = category
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: category.symbol)
                                        .frame(width: 16)
                                        .accessibilityHidden(true)
                                    Text(category.title)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(selection == category ? palette.accentForeground : palette.muted)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 40)
                                .background(selection == category ? Color.accentColor : .clear,
                                            in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection == category ? .isSelected : [])
                            .accessibilityIdentifier("settings.category.\(category.rawValue)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .frame(width: 224)
            .background(palette.text.opacity(0.02))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.categories")

            Rectangle().fill(palette.separator).frame(width: 1)

            Group {
                if selection == .general {
                    GeneralSettingsView(appearance: appearance)
                } else if selection == .library, let library {
                    LibrarySettingsView(service: library, analysis: analysis)
                } else if selection == .integrations, let lastFm {
                    IntegrationsSettingsView(service: lastFm, lyricsPlugins: lyricsPlugins, lyrics: lyrics,
                                             artistArtworkPlugins: artistArtworkPlugins)
                } else if selection == .playback, let player {
                    PlaybackSettingsView(model: player)
                } else if selection == .mobileDevices, let pairing, let mobileSync, let library, let playlists {
                    MobileDevicesSettingsView(pairing: pairing, sync: mobileSync, library: library, playlists: playlists)
                } else if selection == .about {
                    AboutSettingsView(dataDirectory: dataDirectory)
                } else {
                    placeholder
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.content")
        }
        .background(palette.background)
        .accessibilityElement(children: .contain)
    }

    private var placeholder: some View {
        VStack(spacing: 16) {
            Image(systemName: selection.symbol)
                .font(.system(size: 36, weight: .light))
                .accessibilityHidden(true)
            Text(selection.title)
                .font(.title2)
                .accessibilityIdentifier("settings.category.title")
            Text("layout.placeholder")
                .font(.callout)
        }
        .foregroundStyle(palette.muted)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
