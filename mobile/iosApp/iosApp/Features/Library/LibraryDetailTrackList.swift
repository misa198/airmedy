import SwiftUI
import UIKit

struct LibraryDetailTrackList<RowLabel: View>: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    let tracks: [LibraryDetailTrack]
    let trackIDs: [String]
    let accessibilityIDPrefix: String
    let moreOptionsLabel: LocalizedStringResource
    var showsAlbum = true
    var removablePlaylistID: String?
    @Binding var menu: LibraryTrackMenuState
    @ViewBuilder let rowLabel: (LibraryDetailTrack, Int) -> RowLabel

    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            Divider()
            LibraryTrackMenuRow(track: track, moreOptionsLabel: moreOptionsLabel, showsAlbum: showsAlbum,
                                removablePlaylistID: removablePlaylistID, menu: $menu) {
                playback?.play(trackIDs, startIndex: index)
            } rowLabel: {
                rowLabel(track, index)
            }
            .accessibilityIdentifier("\(accessibilityIDPrefix).\(track.id)")
            .padding(.vertical, 6)
        }
        if !tracks.isEmpty { Divider() }
    }
}

struct LibraryTrackMenuRow<RowLabel: View>: View {
    @Environment(\.airmedyColors) private var colors
    @State private var menuFeedback = UIImpactFeedbackGenerator(style: .medium)

    let track: LibraryDetailTrack
    var moreOptionsLabel: LocalizedStringResource = "track_row_more_options"
    var showsAlbum = true
    var removablePlaylistID: String?
    @Binding var menu: LibraryTrackMenuState
    let onPlay: () -> Void
    @ViewBuilder let rowLabel: () -> RowLabel

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                actions
            } label: {
                rowLabel()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            } primaryAction: {
                onPlay()
            }
            .menuIndicator(.hidden)
            .simultaneousGesture(LongPressGesture().onEnded { _ in
                menuFeedback.impactOccurred()
            })

            Menu {
                actions
            } label: {
                Label(moreOptionsLabel, systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(colors.textMuted)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel(Text(moreOptionsLabel))
        }
        .menuStyle(.borderlessButton)
        .menuOrder(.fixed)
        .tint(Color(uiColor: .label))
    }

    private var actions: some View {
        LibraryDetailTrackActions(track: track, showsAlbum: showsAlbum, removablePlaylistID: removablePlaylistID, menu: $menu)
    }
}
