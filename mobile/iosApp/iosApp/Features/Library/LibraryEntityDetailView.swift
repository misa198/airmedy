import OSLog
import SwiftUI

struct LibraryEntityDetailView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(SyncModel.self) private var syncModel: SyncModel?

    let kind: LibraryEntityKind
    let entityID: String

    @State private var details: LibraryEntityDetails?
    @State private var isLoaded = false
    @State private var loadFailed = false

    var body: some View {
        Group {
            if let details {
                LibraryEntityDetailContent(kind: kind, details: details)
            } else {
                LibraryBrowseStatus(query: "", isLoaded: isLoaded, loadFailed: loadFailed,
                                    emptyTitle: "library_entity_unavailable", errorTitle: "library_entities_load_error",
                                    symbol: kind.symbol)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(colors.background)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.library.\(kind.rawValue).detail")
        .task(id: syncModel?.libraryRevision) {
            loadFailed = false
            do {
                let loaded = try await syncModel?.libraryEntityDetails(kind: kind, id: entityID)
                try Task.checkCancellation()
                details = loaded
                isLoaded = true
            } catch {
                guard !Task.isCancelled else { return }
                details = nil
                loadFailed = true
                Log.sync.error("Unable to load library entity detail: \(String(describing: error))")
            }
        }
    }
}

private struct LibraryEntityDetailContent: View {
    let kind: LibraryEntityKind
    let details: LibraryEntityDetails

    @State private var selectedAlbumID: String?
    @State private var albumMenu = LibraryAlbumMenuState()
    @State private var playlistSelection: LibraryEntityPlaylistSelection?

    var body: some View {
        let artistArtwork = kind == .artists
        ScrollView {
            LazyVStack(spacing: 0) {
                LibraryDetailHero(title: Text(details.entity.name), albumCount: details.albums.count,
                                  trackIDs: details.trackIDs, artworkWidth: artistArtwork ? 144 : nil,
                                  moreOptionsLabel: "player_more") {
                    LibraryArtistArtwork(url: details.entity.artworkURL, size: 144, symbol: kind.symbol, symbolSize: 44)
                } menu: {
                    LibraryEntityMenu(addToPlaylist: { playlistSelection = LibraryEntityPlaylistSelection(trackIDs: $0) }) { items in
                        LibraryMenuItems(items: items(details.trackIDs))
                    }
                }
                if !details.albums.isEmpty {
                    Divider().padding(.leading, 56)
                }
                ForEach(details.albums) { album in
                    LibraryAlbumItem(album: album, grid: false, menu: $albumMenu) { selectedAlbumID = album.id }
                        .padding(.vertical, 5)
                        .overlay(alignment: .bottom) { Divider().padding(.leading, 56) }
                }
            }
            .padding(.horizontal, LibraryDetailLayout.horizontalPadding)
            .padding(.top, 16)
        }
        .background(alignment: .top) {
            LibraryDetailArtworkBackdrop(url: artistArtwork ? details.entity.artworkURL : nil)
        }
        .navigationDestination(item: $selectedAlbumID) { id in
            LibraryLinkedAlbumView(albumID: id)
        }
        .sheet(item: $playlistSelection) { selection in
            LibraryPlaylistPicker(trackIDs: selection.trackIDs, mode: kind == .artists ? .entityAdd : .entityMembership)
        }
        .modifier(LibraryAlbumMenuPresentation(state: $albumMenu))
    }
}

#Preview {
    LibraryEntityDetailContent(
        kind: .artists,
        details: LibraryEntityDetails(
            entity: LibraryEntity(id: "artist", name: "An artist"), albums: [], trackIDs: []
        )
    )
    .airmedyTheme(.system)
}
