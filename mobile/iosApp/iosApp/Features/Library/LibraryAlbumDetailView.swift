import SwiftUI

struct LibraryAlbumDetailView: View {
    @Environment(\.airmedyColors) private var colors
    @State private var trackMenu = LibraryTrackMenuState()
    @State private var albumMenu = LibraryAlbumMenuState()

    let album: LibraryAlbum?

    var body: some View {
        Group {
            if let album {
                let ids = album.tracks.map(\.id)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        LibraryDetailHero(title: Text(album.title), subtitle: album.displayArtist,
                                          year: album.year, trackIDs: ids, duration: album.duration) {
                            ArtworkCard(url: album.artworkURL, maxPixelSize: 1024, cornerRadius: 16)
                        } menu: {
                            LibraryAlbumMenu(album: album, state: $albumMenu) { LibraryMenuItems(items: $0()) }
                        }
                        LibraryDetailTrackList(tracks: album.tracks, trackIDs: ids,
                                               accessibilityIDPrefix: "library.album.track",
                                               moreOptionsLabel: "album_track_row_more_options",
                                               showsAlbum: false, fallbackArtworkURL: album.artworkURL,
                                               menu: $trackMenu) { track, index in
                            LibraryAlbumTrackLabel(track: track, index: index)
                        }
                        if let copyright = album.copyright {
                            Text(copyright)
                                .font(.footnote)
                                .foregroundStyle(colors.textMuted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 16)
                        }
                    }
                    .padding(.horizontal, LibraryDetailLayout.horizontalPadding)
                    .padding(.top, 16)
                }
                .background(alignment: .top) {
                    LibraryDetailArtworkBackdrop(url: album.artworkURL)
                }
            } else {
                ContentUnavailableView("album_details_empty_title", systemImage: "opticaldisc",
                                       description: Text("album_details_empty_description"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(colors.background)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.library.album")
        .modifier(LibraryTrackMenuPresentation(menu: $trackMenu))
        .modifier(LibraryAlbumMenuPresentation(state: $albumMenu))
    }
}

private struct LibraryAlbumTrackLabel: View {
    @Environment(\.airmedyColors) private var colors

    let track: LibraryDetailTrack
    let index: Int

    var body: some View {
        HStack(spacing: 12) {
            Text(track.displayNumber(at: index), format: .number.grouping(.never))
                .monospacedDigit()
                .foregroundStyle(colors.textMuted)
                .frame(minWidth: 26, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).font(.body.weight(.semibold)).foregroundStyle(colors.textMain)
                Text(track.artists).font(.subheadline).foregroundStyle(colors.textMuted)
            }
            .lineLimit(1)
        }
        .frame(minHeight: 44)
    }
}
