import SwiftUI

/// The active playback order. Tapping a row plays it; Edit reorders, and a
/// swipe removes a row. Queue rules stay in the playback service.
struct PlayerQueueSheet: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(\.airmedyColors) private var colors

    var body: some View {
        NavigationStack {
            List {
                if let playback {
                    let queue = playback.snapshot.queue
                    ForEach(Array(queue.trackIDs.enumerated()), id: \.element) { index, trackID in
                        row(trackID: trackID, entry: playback.queueEntries[trackID], isCurrent: index == queue.currentIndex)
                            .contentShape(.rect)
                            .onTapGesture { playback.select(trackID) }
                            .swipeActions {
                                Button(role: .destructive) {
                                    playback.remove(trackID)
                                } label: {
                                    Label {
                                        Text("track_context_remove_from_queue")
                                    } icon: {
                                        Image(systemName: "minus.circle")
                                    }
                                }
                            }
                    }
                    .onMove { playback.move(fromOffsets: $0, toOffset: $1) }
                }
            }
            .listStyle(.plain)
            .navigationTitle(Text("player_queue"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
        }
        .accessibilityIdentifier("playerQueue")
    }

    private func row(trackID: String, entry: QueueEntry?, isCurrent: Bool) -> some View {
        HStack(spacing: 12) {
            LocalArtworkImage(url: entry?.artworkURL, maxPixelSize: 120) {
                ZStack {
                    Rectangle().fill(colors.card)
                    Image(systemName: "music.note")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(colors.textMuted)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(.rect(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                if let entry {
                    Text(verbatim: entry.title)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? colors.primary : colors.textMain)
                    Text(verbatim: entry.artist)
                        .font(.subheadline)
                        .foregroundStyle(colors.textMuted)
                } else {
                    Text("player_queue_unknown_track")
                        .foregroundStyle(colors.textMuted)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if isCurrent {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(colors.primary)
                    .accessibilityLabel(Text("player_queue_current"))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("playerQueue.\(trackID)")
    }
}
