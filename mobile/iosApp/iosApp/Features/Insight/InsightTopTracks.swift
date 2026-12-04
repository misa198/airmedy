import SwiftUI

struct InsightTopTracks: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.locale) private var locale
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @State private var expanded = false

    let tracks: [ListeningInsight.Track]

    var body: some View {
        InsightCard("insight_top_tracks", symbol: "music.note.list") {
            if tracks.isEmpty {
                Text("insight_no_top_tracks")
                    .font(.subheadline).foregroundStyle(colors.textMuted).padding(.vertical, 20)
            } else {
                let count = expanded ? tracks.count : min(5, tracks.count)
                VStack(spacing: 0) {
                    ForEach(Array(tracks.prefix(count).enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider() }
                        Button {
                            playback?.play(tracks.map(\.id), startIndex: index)
                        } label: {
                            row(item)
                                .frame(minHeight: 44)
                                .padding(.vertical, 6)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    if tracks.count > 5 {
                        Button(expanded ? "insight_show_less" : "insight_show_more") { expanded.toggle() }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func row(_ item: ListeningInsight.Track) -> some View {
        HStack(spacing: 10) {
            ArtworkCard(url: item.track.artworkURL, cornerRadius: 8)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.track.title).font(.subheadline.weight(.semibold)).foregroundStyle(colors.textMain)
                if !item.track.artists.isEmpty {
                    Text(item.track.artists).font(.caption).foregroundStyle(colors.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Text(insightDuration(item.seconds, locale: locale))
                Text("\(item.plays) plays")
            }
            .font(.caption)
            .foregroundStyle(colors.textMuted)
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
