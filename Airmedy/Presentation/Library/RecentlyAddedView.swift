import AppKit
import SwiftUI

struct RecentlyAddedView: View {
    @Environment(\.openTrackInfo) private var openTrackInfo
    @Environment(\.createPlaylistFromTracks) private var createPlaylist
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var presenter = LiquidGlassContextMenuPresenter()
    @State private var artwork: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 32
        return cache
    }()
    @Binding var destination: SidebarDestination
    let model: PlaybackModel
    let library: LibraryService?
    let playlists: PlaylistService?

    var body: some View {
        LibraryPageLayout(title: Text("sidebar.recently_added")) {
            Group {
                if model.recentlyAddedLoading {
                    ProgressView().controlSize(.large)
                } else if model.recentlyAdded.isEmpty {
                    EmptyPlaceholder(systemImage: "opticaldisc", message: "library.no_tracks")
                } else {
                    VirtualGrid(artworkItems: model.recentlyAdded,
                                configuration: Configuration(theme: palette.theme, accent: palette.accent,
                                                             locale: locale, pending: model.favoritePending,
                                                             reduceMotion: reduceMotion, reduceTransparency: reduceTransparency),
                                configureCell: configure)
                }
            }
        }
        .onDisappear { presenter.closeImmediately() }
        .task {
            await model.refreshRecentlyAdded()
            guard let library else { return }
            for await state in await library.updates() {
                if Task.isCancelled { break }
                if state.phase == .complete && !state.busy { await model.refreshRecentlyAdded() }
            }
        }
    }

    private func configure(_ cell: RecentlyAddedGridCell, track: Track) {
        cell.configure(track: track, palette: palette, locale: locale, library: library, artwork: artwork,
                       reduceMotion: reduceMotion, open: { destination = $0 },
                       play: { model.playRecentlyAdded(track.id) },
                       accessibilityActions: [NSAccessibilityCustomAction(
                        name: String(localized: "track_table.actions", locale: locale)
                       ) { [weak cell] in cell?.showContextMenu() ?? false }]) { point in
            let actions = TrackContextMenu.Actions(track: track, selection: [track], model: model,
                                                   allowsFavorites: library != nil, open: { destination = $0 },
                                                   openTrackInfo: openTrackInfo)
            TrackContextMenu.present(actions, playlists: playlists, createPlaylist: createPlaylist?.handler, at: point,
                                     palette: palette, locale: locale, reduceMotion: reduceMotion, using: presenter)
        }
    }

    private struct Configuration: Equatable {
        let theme: AppTheme
        let accent: Color
        let locale: Locale
        let pending: Set<String>
        let reduceMotion: Bool
        let reduceTransparency: Bool
    }
}
