import AppKit
import SwiftUI

struct GroupedAlbumTracksView: View {
    fileprivate static let tableLeadingPadding: CGFloat = 8

    @Environment(\.openTrackInfo) private var openTrackInfo
    @Environment(\.createPlaylistFromTracks) private var createPlaylist
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("trackTable.compact") private var compact = false
    @State private var options = TrackTableOptions(visible: [.artist, .duration])
    @State private var presenter = LiquidGlassContextMenuPresenter()
    @State private var artwork: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 32
        return cache
    }()

    let content: GroupedAlbumTracks
    let model: PlaybackModel
    let library: LibraryService
    let playlists: PlaylistService?
    let favorites: [String: Bool]
    let open: (SidebarDestination) -> Void

    var body: some View {
        GeometryReader { geometry in
            TrackTableLayout(viewport: geometry.size, options: $options, showsRowActions: true,
                             showsHeader: false) { widths, width, offset in
                table(widths: widths, width: width, viewport: geometry.size.width, offset: offset)
            }
        }
        .background(palette.background)
        .padding(.leading, Self.tableLeadingPadding)
        .accessibilityIdentifier("groupedAlbumTracks")
        .onDisappear { presenter.closeImmediately() }
    }

    private func table(widths: [TrackColumn: CGFloat], width: CGFloat, viewport: CGFloat,
                       offset: CGFloat) -> some View {
        let height = compact ? LibraryTableStyle.compactRowHeight : LibraryTableStyle.rowHeight
        let tracks = TrackTableViewport(tracks: [], columns: options.columns + [.actions], widths: widths,
                                        width: width, viewport: viewport, offset: offset, rowHeight: height, compact: compact,
                                        showsArtwork: false, library: library, currentID: model.tablePlayback.id,
                                        playing: model.tablePlayback.playing, reduceMotion: reduceMotion,
                                        favoritePending: model.favoritePending, palette: palette, locale: locale,
                                        play: { _ in }, toggleFavorite: model.toggleFavorite, open: open)
        return VirtualTable(items: content.rows, width: width, rowHeight: height,
                            appearance: NSAppearance(named: palette.theme == .light ? .aqua : .darkAqua),
                            configuration: Configuration(track: tracks.cellConfiguration, favorites: favorites),
                            verticalIndicatorTrailingInset: max(0, width - offset - viewport),
                            scrollBottomPadding: 36,
                            itemHeight: { row in
                                if case .album(_, let group) = row { return GroupedAlbumHeaderCell.height(for: group) }
                                return height
                            },
                            cellReuseIdentifier: { $0.isAlbum ? "grouped-album-header" : "grouped-album-track" },
                            selectionBackground: LibraryTableStyle.selection(palette),
                            showsSelectionBackground: { !$0.isAlbum },
                            alternatingRowBackground: LibraryTableStyle.alternating(palette),
                            alternatesRow: { row in
                                if case .track(_, _, let index) = row { return index.isMultiple(of: 2) }
                                return false
                            },
                            primaryAction: activate, showContextMenu: showMenu,
                            makeCell: { row -> NSTableCellView in
                                if row.isAlbum { return GroupedAlbumHeaderCell(options: $options) }
                                return TrackNativeRow()
                            }, layoutCell: { cell in
                                if let header = cell as? GroupedAlbumHeaderCell {
                                    header.updateLayout(.init(widths: widths, width: width, viewport: viewport, offset: offset))
                                } else {
                                    (cell as? TrackNativeRow)?.positionPinnedColumns(tracks)
                                }
                            }) { cell, row, _ in
            switch row {
            case .album(let album, let group):
                let albumGroup = content.groups[group]
                (cell as? GroupedAlbumHeaderCell)?.configure(album, group: group, count: albumGroup.trackIDs.count,
                    duration: albumGroup.duration,
                    palette: palette, locale: locale, library: library, cache: artwork,
                    open: album.map { album in { open(.album(album.id, album.title)) } })
            case .track(let track, let group, let index):
                guard let cell = cell as? TrackNativeRow else { return }
                cell.configure(tracks, track: applyingFavorite(track), index: index, cache: artwork)
                cell.bottomBorderColor = index == content.groups[group].tracks.count - 1 ? NSColor(palette.separator) : nil
                cell.activate = { [weak cell] column in
                    if column == .number { playGroup(group, start: track.id) }
                    if column == .actions, let button = cell?.button(.actions), let window = button.window {
                        let anchor = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.minY), to: nil)
                        showMenu(row, [row], window.convertPoint(toScreen: anchor))
                    }
                }
            }
        }
    }

    private func activate(_ row: GroupedAlbumTracks.Row) {
        switch row {
        case .album(let album, _):
            if let album { open(.album(album.id, album.title)) }
        case .track(let track, let group, _):
            playGroup(group, start: track.id)
        }
    }

    private func playGroup(_ group: Int, start: String) {
        model.playTableTracks(content.groups[group].trackIDs, start: start)
    }

    private func applyingFavorite(_ track: Track) -> Track {
        var track = track
        track.isFavorite = favorites[track.id] ?? track.isFavorite
        return track
    }

    private func albumActions(_ group: Int) -> TrackContextMenu.Actions? {
        let tracks = content.groups[group].tracks.map(applyingFavorite)
        guard let first = tracks.first else { return nil }
        return .init(track: first, selection: tracks, model: model, allowsFavorites: true,
                     open: open, openTrackInfo: nil, group: .album)
    }

    private func showMenu(_ row: GroupedAlbumTracks.Row, _ selection: [GroupedAlbumTracks.Row], _ point: CGPoint) {
        let actions: TrackContextMenu.Actions
        switch row {
        case .album(_, let group):
            guard let groupActions = albumActions(group) else { return }
            actions = groupActions
        case .track(let track, _, _):
            let tracks = selection.compactMap { row -> Track? in
                guard case .track(let track, _, _) = row else { return nil }
                return applyingFavorite(track)
            }
            actions = .init(track: applyingFavorite(track), selection: tracks, model: model, allowsFavorites: true,
                            open: open, openTrackInfo: openTrackInfo)
        }
        TrackContextMenu.present(actions, playlists: playlists, createPlaylist: createPlaylist?.handler,
                                 at: point, palette: palette, locale: locale, reduceMotion: reduceMotion, using: presenter)
    }

    private struct Configuration: Equatable {
        let track: TrackTableViewport.CellConfiguration
        let favorites: [String: Bool]
    }
}

private final class GroupedAlbumHeaderCell: NSTableCellView {
    static let artworkSize = DetailHeroMetrics.artworkSize * DetailHeroMetrics.compactArtworkScale
    static let heroBottomPadding: CGFloat = 12

    static func height(for group: Int) -> CGFloat {
        topPadding(for: group) + artworkSize + heroBottomPadding + LibraryTableStyle.headerHeight
    }

    private static func topPadding(for group: Int) -> CGFloat {
        group == 0 ? 24 : 56
    }

    private let state = GroupedAlbumHeroState()
    private let host: NSHostingView<GroupedAlbumHeroHost>
    private let artwork = LibraryCellArtwork()

    init(options: Binding<TrackTableOptions>) {
        host = NSHostingView(rootView: GroupedAlbumHeroHost(state: state, options: options))
        super.init(frame: .zero)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateLayout(_ layout: GroupedAlbumHeroState.Layout) {
        if state.layout != layout { state.layout = layout }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        endDisplay()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endDisplay() }
    }

    private func endDisplay() {
        artwork.reset()
        state.content = nil
        state.artwork = nil
        state.openAlbum = nil
    }

    func configure(_ album: Album?, group: Int, count: Int, duration: Int,
                   palette: ThemePalette, locale: Locale, library: LibraryService,
                   cache: NSCache<NSString, CGImage>, open: (() -> Void)?) {
        state.openAlbum = open
        let content = GroupedAlbumHeroState.Content(
            albumID: album?.id, title: album?.displayTitle(locale: locale) ?? String(localized: "library.unknown_album", locale: locale),
            year: album?.releaseYear ?? 0, trackCount: count, duration: duration,
            topPadding: Self.topPadding(for: group), palette: palette, locale: locale)
        if state.content != content { state.content = content }

        artwork.load(album?.artworkKey ?? "", size: .medium, library: library, cache: cache) { [weak state] image in
            state?.artwork = image
        }
    }
}

@Observable
private final class GroupedAlbumHeroState {
    struct Layout: Equatable {
        let widths: [TrackColumn: CGFloat]
        let width: CGFloat
        let viewport: CGFloat
        let offset: CGFloat
    }

    struct Content: Equatable {
        let albumID: String?
        let title: String
        let year: Int
        let trackCount: Int
        let duration: Int
        let topPadding: CGFloat
        let palette: ThemePalette
        let locale: Locale
    }

    var layout: Layout?
    var content: Content?
    var artwork: CGImage?
    @ObservationIgnored var openAlbum: (() -> Void)?
}

private struct GroupedAlbumHeroHost: View {
    let state: GroupedAlbumHeroState
    @Binding var options: TrackTableOptions

    var body: some View {
        if let content = state.content, let layout = state.layout {
            let leadingPadding = DetailHeroMetrics.horizontalPadding - GroupedAlbumTracksView.tableLeadingPadding
            VStack(alignment: .leading, spacing: 0) {
                GroupedAlbumHero(state: state, content: content)
                    .id(content.albumID)
                    .frame(width: max(0, layout.viewport - leadingPadding - 8), height: GroupedAlbumHeaderCell.artworkSize,
                           alignment: .leading)
                    .padding(.leading, layout.offset + leadingPadding)
                    .padding(.top, content.topPadding)
                    .padding(.bottom, GroupedAlbumHeaderCell.heroBottomPadding)
                TrackTableHeader(options: $options, widths: layout.widths, viewport: layout.viewport,
                                 offset: layout.offset, width: layout.width, allowsSorting: false)
                    .id(content.albumID)
            }
            .frame(width: layout.width, alignment: .leading)
            .environment(\.themePalette, content.palette)
            .environment(\.locale, content.locale)
            .environment(\.colorScheme, content.palette.theme.colorScheme ?? .light)
        }
    }
}

private struct GroupedAlbumHero: View {
    let state: GroupedAlbumHeroState
    let content: GroupedAlbumHeroState.Content

    var body: some View {
        DetailHero(title: Text(verbatim: content.title), artwork: [state.artwork], placeholder: "opticaldisc",
                   year: content.year, titleLineLimit: 1, artworkScale: DetailHeroMetrics.compactArtworkScale,
                   trackCount: content.trackCount, duration: content.duration,
                   open: content.albumID.map { _ in { state.openAlbum?() } },
                   openIdentifier: content.albumID.map { "groupedAlbum.open.\($0)" } ?? "") {
            EmptyView()
        } menuButton: {
            EmptyView()
        }
    }
}
