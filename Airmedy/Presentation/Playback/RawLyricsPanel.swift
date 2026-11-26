import SwiftUI

struct RawLyricsPanel: View {
    let player: PlaybackModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let track = player.snapshot.current, player.canFindLyrics {
                HStack {
                    Button("context_menu.find_lyrics", systemImage: "magnifyingglass") {
                        player.findLyricsTrack = track
                    }
                    Spacer()
                    Button("context_menu.refresh_lyrics", systemImage: "arrow.clockwise") {
                        player.refreshLyrics(track.id)
                    }
                    .labelStyle(.iconOnly)
                    .help(Text("context_menu.refresh_lyrics"))
                }
                .buttonStyle(.plain)
            }
            LyricsPanel(player: player) { lyric in
                ScrollView {
                    Text(verbatim: lyric.content)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(player.snapshot.current?.id)
                .accessibilityIdentifier("lyrics.raw")
            }
        }
        .padding(16)
    }
}

struct LyricsPanel<Content: View>: View {
    let player: PlaybackModel
    @ViewBuilder let content: (Lyric) -> Content

    var body: some View {
        let lyrics = player.snapshot.lyrics
        let track = player.snapshot.current
        VStack(alignment: .leading, spacing: 12) {
            if lyrics.loading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: lyrics.lyric == nil ? .infinity : nil)
            }
            if lyrics.failed {
                Text("lyrics.load_failed")
                    .foregroundStyle(.secondary)
            }
            if let lyric = lyrics.lyric {
                content(lyric)
            } else if !lyrics.loading && !lyrics.failed {
                Text(track == nil ? "player.selectTrack" : "lyrics.empty")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
