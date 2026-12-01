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

// MARK: - Lyrics

enum LyricsSourceOption: String, CaseIterable, Identifiable {
    case desktop
    case autoFetch

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .desktop: "lyrics_source_desktop"
        case .autoFetch: "lyrics_source_auto_fetch"
        }
    }
}

/// A reorderable row in the providers or formats list.
private struct LyricsRankedItem: Identifiable, Hashable {
    let id: String
    let name: Text
    var subtitle: Text?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// UI only: sources, providers, and format priority are local sample state
/// until the lyrics plugin service is wired up.
struct LyricsSettingsView: View {
    @State private var preferredSource: LyricsSourceOption = .desktop
    @State private var providers: [LyricsRankedItem] = [
        LyricsRankedItem(id: "lrclib", name: Text(verbatim: "LRCLIB"), subtitle: Text("lyrics_plugin_bundled")),
        LyricsRankedItem(id: "lrc-red", name: Text(verbatim: "lrc.red"), subtitle: Text("lyrics_plugin_bundled")),
    ]
    @State private var formats: [LyricsRankedItem] = [
        LyricsRankedItem(id: "lqe", name: Text(verbatim: "Lyricify Quick Export")),
        LyricsRankedItem(id: "lys", name: Text(verbatim: "Lyricify Syllable")),
        LyricsRankedItem(id: "yrc", name: Text(verbatim: "NetEase YRC")),
        LyricsRankedItem(id: "qrc", name: Text(verbatim: "QQ QRC")),
        LyricsRankedItem(id: "lyl", name: Text(verbatim: "Lyricify Lines")),
        LyricsRankedItem(id: "plain", name: Text("lyrics_format_plain_text")),
    ]

    var body: some View {
        ThemedList {
            Section {
                SettingsMenuPicker(
                    label: Text("lyrics_preferred_source"),
                    options: LyricsSourceOption.allCases,
                    selection: $preferredSource
                ) { Text($0.title) }
            } header: {
                Text("lyrics_data_sources")
            }

            Section {
                ForEach($providers, editActions: .move) { $provider in
                    rankedRow(provider)
                }
                Button {
                    // Plugin installation not implemented yet.
                } label: {
                    Label {
                        Text("lyrics_plugins_install")
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            } header: {
                Text("lyrics_plugin_providers")
            }

            Section {
                ForEach($formats, editActions: .move) { $format in
                    rankedRow(format)
                }
            } header: {
                Text("lyrics_plugin_formats")
            }
        }
        .settingsPage(.lyrics)
    }

    private func rankedRow(_ item: LyricsRankedItem) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                item.name
                if let subtitle = item.subtitle {
                    subtitle
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }
}

#Preview("Last.fm") {
    NavigationStack {
        LastFmSettingsView()
    }
}

#Preview("Lyrics") {
    NavigationStack {
        LyricsSettingsView()
    }
}
