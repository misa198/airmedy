import SwiftUI

struct LibraryPlaylistDetailView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncModel.self) private var syncModel: SyncModel?

    let playlist: LibraryPlaylist?
    var isLoading = false
    var onEdited: (() async -> Void)?

    @State private var trackMenu = LibraryTrackMenuState()
    @State private var menu = LibraryPlaylistMenuState()

    var body: some View {
        Group {
            if let playlist {
                let ids = playlist.trackIDs
                ScrollView {
                    LazyVStack(spacing: 0) {
                        LibraryDetailHero(title: playlist.title, trackIDs: ids, duration: playlist.duration,
                                          showsMenuWhenEmpty: syncModel != nil && !playlist.isSmart) {
                            LibraryPlaylistArtwork(playlist: playlist, maxPixelSize: 1024, cornerRadius: 16, placeholderSize: 48)
                        } menu: {
                            LibraryPlaylistMenu(playlist: playlist, state: $menu) { LibraryMenuItems(items: $0()) }
                        }
                        LibraryDetailTrackList(tracks: playlist.tracks, trackIDs: ids,
                                               accessibilityIDPrefix: "library.playlist.track",
                                               moreOptionsLabel: "track_row_more_options",
                                               removablePlaylistID: playlist.isFavorites || playlist.isSmart || playlist.syncFailed
                                                   ? nil : playlist.id, menu: $trackMenu) { track, _ in
                            LibraryArtworkRowLabel(title: track.title, subtitle: track.artists, artworkURL: track.artworkURL)
                        }
                        .environment(\.showsAddToPlaylist, false)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                }
                .background(alignment: .top) {
                    LibraryDetailArtworkBackdrop(url: playlist.artworkURLs.first)
                }
            } else if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("playlist_details_empty_title", systemImage: "music.note.list",
                                       description: Text("playlist_details_empty_description"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(colors.background)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.library.playlist")
        .modifier(LibraryTrackMenuPresentation(menu: $trackMenu))
        .modifier(LibraryPlaylistMenuPresentation(state: $menu, onEdited: onEdited, onDeleted: { dismiss() }))
    }
}

#Preview {
    NavigationStack {
        LibraryPlaylistDetailView(playlist: LibraryPlaylist(id: "preview", name: "Evening Mix", tracks: [
            LibraryDetailTrack(id: "first", title: "First track", artists: "An artist", duration: 215)
        ], customArtworkURL: nil))
    }
    .airmedyTheme(.system)
}
