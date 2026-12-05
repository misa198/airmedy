import OSLog
import SwiftUI

struct LibraryPlaylistDetailView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(AppRouter.self) private var router: AppRouter?

    let playlist: LibraryPlaylist?
    var isLoading = false
    var onEdited: (() async -> Void)?

    @State private var trackMenu = LibraryTrackMenuState()
    @State private var menu = LibraryPlaylistMenuState()
    @State private var isReordering = false
    @State private var reorderedIDs: [String] = []
    @State private var drag: LibraryPlaylistReorderDrag?
    @State private var scrollPosition = ScrollPosition()
    @State private var scroll = LibraryPlaylistReorderScroll()
    @State private var pendingMoves = 0
    @State private var moveFailed = false

    var body: some View {
        Group {
            if let playlist {
                trackList(playlist)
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
        // The tab bar minimizes on scroll and its glass, like the mini player, takes touches, which
        // shifts the bottom edge and covers rows mid-drag; reordering gets the full height instead.
        .toolbarVisibility(isReordering ? .hidden : .visible, for: .tabBar)
        .onAppear { router?.hidesBottomAccessory = isReordering }
        // Leaving the screen, by Back or another tab, restores the accessory for other screens.
        .onDisappear { router?.hidesBottomAccessory = false }
        .toolbar {
            if isReordering {
                ToolbarItem(placement: .confirmationAction) {
                    Button("playlist_reorder_done", systemImage: "checkmark") { isReordering = false }
                        .accessibilityIdentifier("library.playlist.reorder.done")
                }
            }
        }
        .accessibilityIdentifier("screen.library.playlist")
        .modifier(LibraryTrackMenuPresentation(menu: $trackMenu))
        .modifier(LibraryPlaylistMenuPresentation(state: $menu, onEdited: onEdited, onDeleted: { dismiss() }))
        .onChange(of: playlist?.trackIDs) { _, trackIDs in
            // Moves already applied locally; adopt the projection once no move is in flight.
            if pendingMoves == 0, drag == nil { reorderedIDs = trackIDs ?? [] }
        }
        .onChange(of: playlist?.canReorder) { _, canReorder in
            if canReorder != true { isReordering = false }
        }
        .onChange(of: isReordering) { _, reordering in
            if !reordering { drag = nil }
            router?.hidesBottomAccessory = reordering
        }
        .task(id: drag?.trackID) {
            if drag != nil { await autoScroll() }
        }
        .onChange(of: drag?.targetIndex) { old, new in
            // Gesture and auto-scroll both move the target; tick once per row passed.
            if let old, let new, old != new { ReorderHaptics.pass() }
        }
        .alert("playlist_reorder_error", isPresented: $moveFailed) {
            Button("ok", role: .cancel) {}
        }
    }

    /// The playlist's tracks in the latest known order. Until a reload after a move arrives,
    /// that is the order the listener just arranged.
    private func orderedTracks(_ playlist: LibraryPlaylist) -> [LibraryDetailTrack] {
        guard reorderedIDs.count == playlist.tracks.count, reorderedIDs != playlist.trackIDs,
              Set(reorderedIDs) == Set(playlist.trackIDs) else { return playlist.tracks }
        let tracksByID = Dictionary(playlist.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return reorderedIDs.compactMap { tracksByID[$0] }
    }

    private func hero(_ playlist: LibraryPlaylist, trackIDs: [String]) -> some View {
        LibraryDetailHero(title: playlist.title, trackIDs: trackIDs, duration: playlist.duration,
                          showsMenuWhenEmpty: syncModel != nil && !playlist.isSmart) {
            LibraryPlaylistArtwork(playlist: playlist, maxPixelSize: 1024, cornerRadius: 16, placeholderSize: 48)
        } menu: {
            LibraryPlaylistMenu(playlist: playlist, state: $menu, onReorder: isReordering ? nil : {
                reorderedIDs = playlist.trackIDs
                isReordering = true
            }) { LibraryMenuItems(items: $0()) }
        }
    }

    /// One scroll view serves both modes, so entering or leaving Reorder keeps the scroll position.
    private func trackList(_ playlist: LibraryPlaylist) -> some View {
        let tracks = orderedTracks(playlist)
        let trackIDs = tracks.map(\.id)
        return ScrollView {
            LazyVStack(spacing: 0) {
                hero(playlist, trackIDs: trackIDs)
                    .padding(.horizontal, LibraryDetailLayout.horizontalPadding)
                if isReordering {
                    LibraryPlaylistReorderRows(tracks: playlist.tracks, trackIDs: reorderedIDs, drag: $drag,
                                               scroll: scroll) { drop($0, playlistID: playlist.id) }
                        .padding(.horizontal, LibraryDetailLayout.trackRowHorizontalPadding)
                } else {
                    LibraryDetailTrackList(tracks: tracks, trackIDs: trackIDs,
                                           accessibilityIDPrefix: "library.playlist.track",
                                           moreOptionsLabel: "track_row_more_options",
                                           removablePlaylistID: playlist.isFavorites || playlist.isSmart || playlist.syncFailed
                                               ? nil : playlist.id, menu: $trackMenu) { track, _ in
                        LibraryArtworkRowLabel(title: track.title, subtitle: track.artists, artworkURL: track.artworkURL)
                    }
                    .environment(\.showsAddToPlaylist, false)
                    .padding(.horizontal, LibraryDetailLayout.trackRowHorizontalPadding)
                }
            }
            .padding(.top, 16)
        }
        .scrollPosition($scrollPosition)
        // While a row is held, only auto-scroll moves the content.
        .scrollDisabled(drag != nil)
        .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, geometry in scroll.record(geometry) }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in scroll.viewportFrame = frame }
        .background(alignment: .top) {
            LibraryDetailArtworkBackdrop(url: playlist.artworkURLs.first)
        }
    }

    /// Scrolls while the finger rests near an edge, until the row reaches the end of the list.
    private func autoScroll() async {
        let clock = ContinuousClock()
        var last = clock.now
        while !Task.isCancelled, var current = drag {
            let now = clock.now
            let elapsed = min((now - last) / .seconds(1), 0.05)
            last = now
            let step = scroll.nextStep(elapsed: elapsed)
            if step != 0, !current.reachesEdge(movingDown: step > 0) {
                scroll.scroll(by: step, position: &scrollPosition)
                current.scrollDelta += step
                drag = current
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    private func drop(_ finished: LibraryPlaylistReorderDrag, playlistID: String) {
        let ids = finished.reorderedIDs
        withAnimation(.smooth(duration: 0.22)) {
            reorderedIDs = ids
            drag = nil
        }
        guard let syncModel, ids != finished.trackIDs else { return }
        let anchors = LibraryPlaylist.moveAnchors(ids, trackID: finished.trackID)
        pendingMoves += 1
        Task {
            do {
                try await syncModel.moveTrack(finished.trackID, playlistID: playlistID,
                                              previousTrackID: anchors.previous, nextTrackID: anchors.next)
            } catch {
                Log.sync.error("Unable to move playlist track: \(String(describing: error))")
                // Leave reordering and drop the local order so the list shows the stored order again.
                isReordering = false
                reorderedIDs = []
                moveFailed = true
            }
            pendingMoves -= 1
        }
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
