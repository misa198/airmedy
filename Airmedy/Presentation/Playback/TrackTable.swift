import AppKit
import SwiftUI

extension TrackColumn {
    var label: LocalizedStringKey {
        switch self {
        case .number: "#"
        case .title: "track_table.title"
        case .artist: "track_table.artist"
        case .duration: "track_table.duration"
        case .album: "track_table.album"
        case .year: "track_table.year"
        case .releaseDate: "track_table.releaseDate"
        case .originalDate: "track_table.originalDate"
        case .genre: "track_table.genre"
        case .favorite: "track_table.favorite"
        case .playCount: "track_table.playCount"
        case .listenedTime: "analytics.total_time"
        case .discNumber: "track_table.discNumber"
        case .trackNumber: "track_table.trackNumber"
        case .albumArtist: "track_table.albumArtist"
        case .composer: "track_info.composer"
        case .dateAdded: "track_table.dateAdded"
        case .actions: "track_table.actions"
        }
    }
}

struct TrackTable: View {
    @Environment(\.openTrackInfo) private var openTrackInfo
    @Environment(\.createPlaylistFromTracks) private var createPlaylist
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var menuPresenter = LiquidGlassContextMenuPresenter()
    let tracks: [Track]
    let model: PlaybackModel
    let library: LibraryService?
    let compact: Bool
    @Binding var options: TrackTableOptions
    let isQueue: Bool
    var showsArtwork = true
    var playlists: PlaylistService? = nil
    var playlist: Playlist?
    var active = true
    var locateRequest = 0
    var orderRevision = 0
    var move: ((Track, Track?, Track?) async -> Bool)?
    var listeningMetrics: [String: ListeningInsights.RankedTrack]?
    var scrollPosition: LibraryScrollPosition<Track.ID>?
    let open: (SidebarDestination) -> Void

    private var currentID: String? { model.tablePlayback.id }
    private var height: CGFloat { compact ? LibraryTableStyle.compactRowHeight : LibraryTableStyle.rowHeight }
    private var gripWidth: CGFloat { move == nil ? 0 : 28 }
    var body: some View {
        GeometryReader { viewport in
            if tracks.isEmpty {
                EmptyPlaceholder(systemImage: "music.note",
                                 message: isQueue ? "player.queue_empty" : "library.no_tracks")
                    .frame(maxHeight: .infinity)
            } else {
                TrackTableLayout(viewport: viewport.size, options: $options, gripWidth: gripWidth,
                                 showsRowActions: isQueue, showsHeader: !isQueue,
                                 allowsSorting: listeningMetrics == nil,
                                 headerHasBackground: listeningMetrics == nil) { widths, width, offset in
                    TrackTableViewport(tracks: tracks, columns: options.columns + (isQueue ? [.actions] : []),
                                       widths: widths, width: width, viewport: viewport.size.width, offset: offset,
                                       rowHeight: height, compact: compact, showsArtwork: showsArtwork, library: library,
                                       currentID: currentID, playing: model.tablePlayback.playing,
                                       reduceMotion: reduceMotion,
                                       favoritePending: model.favoritePending, palette: palette, locale: locale,
                                       play: play, toggleFavorite: model.toggleFavorite, open: open,
                                       showContextMenu: { showContextMenu($0, selection: $1, at: $2) },
                                       showTransientContextMenu: isQueue ? { track, point, onDismiss in
                                           showContextMenu(track, selection: [track], at: point, onDismiss: onDismiss)
                                       } : nil,
                                       gripWidth: gripWidth,
                                       gripOpacity: isQueue ? 0.55 : 0.7,
                                       orderRevision: orderRevision, move: move,
                                       revealsCurrent: isQueue && active, revealRequest: locateRequest,
                                       listeningMetrics: listeningMetrics, scrollPosition: scrollPosition)
                }
            }
        }
        .foregroundStyle(palette.text)
        .background(isQueue || listeningMetrics != nil ? Color.clear : palette.background)
        .accessibilityIdentifier(listeningMetrics != nil ? "home.analytics.topTracks.table"
                                  : isQueue ? "fullscreen.queue.table" : "tracks.table")
        .onChange(of: active) { _, active in
            if !active { menuPresenter.closeImmediately() }
        }
        .onDisappear { menuPresenter.closeImmediately() }
    }

    private func showContextMenu(_ track: Track, selection: [Track], at point: CGPoint,
                                 onDismiss: (() -> Void)? = nil) {
        let actions = TrackContextMenu.Actions(track: track, selection: selection, model: model,
                                               allowsFavorites: library != nil, open: open, openTrackInfo: openTrackInfo,
                                               isQueue: isQueue, playlist: playlist)
        TrackContextMenu.present(actions, playlists: playlists, createPlaylist: createPlaylist?.handler, at: point,
                                 palette: palette, locale: locale, reduceMotion: reduceMotion,
                                 using: menuPresenter, onDismiss: onDismiss)
    }

    private func play(_ id: String) {
        if isQueue { model.select(id) }
        else { model.playTableTracks(tracks.map(\.id), start: id) }
    }
}

struct TrackTableLayout<Rows: View>: View {
    let viewport: CGSize
    @Binding var options: TrackTableOptions
    var gripWidth: CGFloat = 0
    var showsRowActions = false
    var showsHeader = true
    var allowsSorting = true
    var headerHasBackground = true
    @ViewBuilder let rows: ([TrackColumn: CGFloat], CGFloat, CGFloat) -> Rows

    @State private var offset: CGFloat = 0

    private var layoutWidths: [TrackColumn: CGFloat] {
        let actionsWidth = showsRowActions ? TrackColumn.actions.minimum : 0
        var widths = options.layoutWidths(for: viewport.width - gripWidth - actionsWidth)
        if showsRowActions { widths[.actions] = actionsWidth }
        return widths
    }

    var body: some View {
        let widths = layoutWidths
        let width = max(viewport.width, widths.values.reduce(gripWidth, +))
        let overflow = width - viewport.width
        let visibleOffset = min(offset, overflow)
        ScrollView(.horizontal) {
            VStack(spacing: 0) {
                if showsHeader {
                    TrackTableHeader(options: $options, widths: widths, viewport: viewport.width,
                                     offset: visibleOffset, width: width, gripWidth: gripWidth,
                                     allowsSorting: allowsSorting, showsBackground: headerHasBackground)
                }
                rows(widths, width, visibleOffset)
            }
            .frame(width: width, height: viewport.height)
        }
        .scrollIndicators(overflow > 0.5 ? .automatic : .never, axes: .horizontal)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            min(overflow, max(0, geometry.contentOffset.x + geometry.contentInsets.leading))
        } action: { _, x in offset = x }
    }
}

struct TrackTableHeader: View {
    @Environment(\.themePalette) private var palette
    @State private var columnDropTarget: TrackColumn?

    @Binding var options: TrackTableOptions
    let widths: [TrackColumn: CGFloat]
    let viewport: CGFloat
    let offset: CGFloat
    let width: CGFloat
    var gripWidth: CGFloat = 0
    var allowsSorting = true
    var showsBackground = true

    private var columns: [TrackColumn] { options.columns }

    private func strip<Leading: View, Cell: View>(
        _ widths: [TrackColumn: CGFloat], viewport: CGFloat, height: CGFloat,
        @ViewBuilder leading: () -> Leading, @ViewBuilder cell: @escaping (TrackColumn) -> Cell
    ) -> some View {
        let left = widths[.number, default: LibraryTableStyle.numberWidth] + gripWidth
        return HStack(spacing: 0) {
            ForEach(columns, id: \.self) { column in
                cell(column)
                    .frame(width: widths[column], height: height, alignment: column.flexible || column == .dateAdded ? .leading : .center)
                    .clipped()
            }
        }
        .frame(width: width - left, alignment: .leading)
        .padding(.leading, left)
        .modifier(TrackTablePinnedColumn(offset: offset, width: left, viewport: viewport,
                                        leading: leading().frame(width: left, height: height)))
        .frame(height: height)
        .lineLimit(1)
    }

    var body: some View {
        strip(widths, viewport: viewport, height: LibraryTableStyle.headerHeight) {
            Text("#")
                .foregroundStyle(palette.muted)
                .frame(maxWidth: .infinity)
                .padding(.leading, gripWidth)
                .overlay(alignment: .trailing) { resizeHandle(.number, widths: widths) }
        } cell: { [self] column in
            Group {
                if allowsSorting && column.sortable {
                    LibraryTableSortButton(title: column.label, selected: options.sort == column,
                                           descending: options.descending) { options.cycle(column) }
                } else if column == .favorite {
                    Image(systemName: "star").accessibilityLabel(Text(column.label))
                } else {
                    Text(column.label)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("trackTable.header.\(column.rawValue)")
                }
            }
            .foregroundStyle(allowsSorting && column.sortable && options.sort == column ? palette.accent : palette.muted)
            .padding(.leading, LibraryTableStyle.cellInset)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background {
                if columnDropTarget == column {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(palette.accent.opacity(0.12))
                        .strokeBorder(palette.accent.opacity(0.7), lineWidth: 1)
                        .padding(.vertical, 4)
                }
            }
            .contentShape(Rectangle())
            .help(Text(column.label))
            .draggable("airmedy.column.\(column.rawValue)") {
                Text(column.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 10)
                    .frame(width: widths[column] ?? column.minimum, height: 36, alignment: .leading)
                    .foregroundStyle(palette.text)
                    .background(palette.surface, in: .rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(palette.separator) }
            }
            .dropDestination(for: String.self) { values, _ in
                columnDropTarget = nil
                guard let value = values.first, value.hasPrefix("airmedy.column."),
                      let source = TrackColumn(rawValue: String(value.dropFirst("airmedy.column.".count))),
                      source != column, columns.contains(source) else { return false }
                var next = options
                next.order += TrackColumn.libraryColumns.filter { !options.order.contains($0) }
                let from = next.order.firstIndex(of: source)
                let to = next.order.firstIndex(of: column)
                guard let from, let to else { return false }
                next.order.remove(at: from)
                next.order.insert(source, at: to)
                options = next
                return true
            } isTargeted: { targeted in
                if targeted { columnDropTarget = column }
                else if columnDropTarget == column { columnDropTarget = nil }
            }
            .overlay(alignment: .trailing) { resizeHandle(column, widths: widths) }
        }
        .libraryTableHeader(palette, showsBackground: showsBackground)
    }

    private func resizeHandle(_ column: TrackColumn, widths: [TrackColumn: CGFloat]) -> some View {
        LibraryTableResizeHandle(width: widths[column, default: column.minimum], minimum: column.minimum) {
            options.widths[column] = $0
        }
    }
}

private struct TrackTablePinnedColumn<Leading: View>: ViewModifier {
    let offset: CGFloat
    let width: CGFloat
    let viewport: CGFloat
    let leading: Leading

    func body(content: Content) -> some View {
        content
            .clipShape(TrackTableColumnClip(x: offset + width, width: max(0, viewport - width)))
            .overlay(alignment: .leading) { leading.offset(x: offset) }
    }
}

private struct TrackTableColumnClip: Shape {
    var x: CGFloat
    var width: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: x, y: rect.minY, width: width, height: rect.height))
    }
}
