import SwiftUI

struct LibraryDetailTrackList<RowLabel: View>: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    let tracks: [LibraryDetailTrack]
    let trackIDs: [String]
    let accessibilityIDPrefix: String
    let moreOptionsLabel: LocalizedStringResource
    @Binding var sheet: LibraryTrackSheet?
    @ViewBuilder let rowLabel: (LibraryDetailTrack, Int) -> RowLabel

    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            Divider()
            HStack(spacing: 0) {
                Button { playback?.play(trackIDs, startIndex: index) } label: {
                    rowLabel(track, index)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(playback == nil)
                .contextMenu { LibraryDetailTrackActions(track: track, sheet: $sheet) }
                .accessibilityIdentifier("\(accessibilityIDPrefix).\(track.id)")

                Menu {
                    LibraryDetailTrackActions(track: track, sheet: $sheet)
                } label: {
                    Label(moreOptionsLabel, systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(colors.textMuted)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .menuStyle(.borderlessButton)
                .menuOrder(.fixed)
                .accessibilityLabel(Text(moreOptionsLabel))
            }
            .padding(.vertical, 6)
        }
        if !tracks.isEmpty { Divider() }
    }
}
