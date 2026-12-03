import OSLog
import SwiftUI
import UIKit

struct PlayerQueueDragGeometry {
    static func rowFrame(touchY: CGFloat, grabOffset: CGFloat, height: CGFloat, in viewport: CGRect) -> CGRect {
        let top = min(max(touchY - grabOffset, 0), max(viewport.height - height, 0))
        return CGRect(x: viewport.minX, y: viewport.minY + top, width: viewport.width, height: height)
    }

    static func scrollSpeed(touchY: CGFloat, height: CGFloat) -> CGFloat {
        let edge = min(52, height / 2)
        guard edge > 0 else { return 0 }
        let above = max(edge - touchY, 0)
        let below = max(touchY - (height - edge), 0)
        return min(max((below - above) / edge, -1), 1) * 520
    }

    /// The table's height and bottom inset inside a viewport `visible` tall. The table is at
    /// least the player's `stable` height; the inset ends the scroll range where the panel at its
    /// `resting` height ends, which a reorder keeps while the panel grows.
    static func tableLayout(visible: CGFloat, resting: CGFloat, stable: CGFloat) -> (height: CGFloat, bottomInset: CGFloat) {
        let height = max(visible, resting, stable)
        return (height, max(0, height - resting))
    }

    /// The content offset that brings a dropped row back inside a panel `visible` tall, or nil when
    /// it is already there. A drop near the end can land where the returning controls will cover it.
    static func revealOffset(rowMinY: CGFloat, rowMaxY: CGFloat, offset: CGFloat, visible: CGFloat) -> CGFloat? {
        if rowMaxY > offset + visible { return max(0, min(rowMinY, rowMaxY - visible)) }
        if rowMinY < offset { return max(0, rowMinY) }
        return nil
    }

    /// Whether the panel's current height is its resting height. A reorder holds the previous one;
    /// after the drop it is kept until the growing panel has shrunk back.
    static func panelIsAtRest(visible: CGFloat, resting: CGFloat, holding: Bool, returning: Bool) -> Bool {
        if holding { return false }
        return !returning || visible <= resting + 0.5
    }

    static func canMove(from source: Int, to target: Int, centerY: CGFloat, targetMidY: CGFloat,
                        scrollSpeed: CGFloat) -> Bool {
        if target < source { return scrollSpeed <= 0 && centerY <= targetMidY }
        return target > source && scrollSpeed >= 0 && centerY >= targetMidY
    }
}

/// Inline queue with vertical long-press reordering and swipe-to-remove rows.
struct PlayerQueuePanel: UIViewRepresentable {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playerPanelStableHeight) private var stableHeight
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(PlayerLyricsModel.self) private var lyrics: PlayerLyricsModel?
    @Environment(AppRouter.self) private var router: AppRouter?
    @ScaledMetric(relativeTo: .subheadline) private var rowTextHeight: CGFloat = 38

    let playback: PlaybackModel
    let queue: PlaybackSnapshot.Queue
    let entries: [String: QueueEntry]
    let isPlaying: Bool
    let rowInsets: EdgeInsets
    @Binding var menu: LibraryTrackMenuState
    let onNavigate: (LibraryTrackDestination) -> Void
    let onReorderDragChanged: (Bool) -> Void
    /// While a row is dragged the controls collapse and the panel grows; the list keeps its layout.
    var isReordering = false

    private var rowHeight: CGFloat { max(44, ceil(rowTextHeight)) + 8 }

    func makeCoordinator() -> Coordinator { Coordinator(panel: self) }

    func makeUIView(context: Context) -> Viewport {
        let viewport = Viewport(frame: .zero)
        let table = viewport.table
        table.register(UITableViewCell.self, forCellReuseIdentifier: "track")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        let reorder = UILongPressGestureRecognizer(target: context.coordinator,
                                                    action: #selector(Coordinator.handleReorder(_:)))
        reorder.delegate = context.coordinator
        table.addGestureRecognizer(reorder)
        table.backgroundColor = .clear
        table.tintColor = .label
        table.separatorStyle = .none
        table.contentInsetAdjustmentBehavior = .never
        table.accessibilityIdentifier = "playerQueue"
        return viewport
    }

    func updateUIView(_ viewport: Viewport, context: Context) {
        let table = viewport.table
        table.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        table.semanticContentAttribute = layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        viewport.stableHeight = stableHeight
        viewport.holdsRestingHeight = isReordering
        context.coordinator.update(self, in: table)
    }

    static func dismantleUIView(_ viewport: Viewport, coordinator: Coordinator) {
        coordinator.stopReordering()
    }

    final class Viewport: UIView {
        static let rowSlideKey = "queueRowSlide"
        let table = UITableView(frame: .zero, style: .plain)
        /// The player's height. The table always lays out at least this tall and the viewport
        /// clips it, so the panel growing during a reorder only reveals more rows.
        var stableHeight: CGFloat = 0 {
            didSet {
                guard stableHeight != oldValue else { return }
                returningToRest = false
                setNeedsLayout()
            }
        }
        /// Keeps the scroll range of the panel's height with the controls shown.
        var holdsRestingHeight = false {
            didSet {
                guard holdsRestingHeight != oldValue else { return }
                // The panel shrinks back over several frames; a shorter inset on the way would clamp
                // the scroll offset and push the dropped rows below the panel.
                if !holdsRestingHeight { returningToRest = true }
                setNeedsLayout()
            }
        }
        private(set) var restingHeight: CGFloat = 0
        private var returningToRest = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            table.frame = bounds
            table.estimatedRowHeight = 0
            addSubview(table)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if restingHeight == 0 || PlayerQueueDragGeometry.panelIsAtRest(
                visible: bounds.height, resting: restingHeight, holding: holdsRestingHeight, returning: returningToRest
            ) {
                returningToRest = false
                restingHeight = bounds.height
            }
            let layout = PlayerQueueDragGeometry.tableLayout(visible: bounds.height, resting: restingHeight,
                                                             stable: stableHeight)
            let frame = CGRect(x: 0, y: 0, width: bounds.width, height: layout.height)
            if table.frame != frame { table.frame = frame }
            if table.contentInset.bottom != layout.bottomInset {
                table.contentInset.bottom = layout.bottomInset
                table.verticalScrollIndicatorInsets.bottom = layout.bottomInset
            }
        }

        required init?(coder: NSCoder) { nil }

        static func menuLiftPreview(for row: UIView) -> UITargetedPreview {
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            return UITargetedPreview(view: row, parameters: parameters)
        }

        func showDragPreview(_ content: UIView, forRow row: CGRect) -> UIView {
            // The preview stays in viewport coordinates while the rows scroll beneath it.
            let preview = UIView(frame: table.convert(row, to: self))
            preview.backgroundColor = UIColor.white.withAlphaComponent(0.20)
            preview.isUserInteractionEnabled = false
            preview.accessibilityElementsHidden = true
            content.frame = preview.bounds
            preview.addSubview(content)
            addSubview(preview)
            return preview
        }

        func moveRowDuringAutoscroll(from source: IndexPath, to destination: IndexPath, animated: Bool) {
            guard source != destination else { return }
            let translations = animated ? table.visibleCells.reduce(into: [String: CGFloat]()) { result, cell in
                if let id = cell.accessibilityIdentifier, let layer = cell.contentView.layer.presentation() {
                    result[id] = layer.affineTransform().ty
                }
            } : [:]
            let offset = table.contentOffset
            UIView.performWithoutAnimation {
                table.moveRow(at: source, to: destination)
                table.layoutIfNeeded()
                if table.contentOffset != offset {
                    table.contentOffset = offset
                    table.layoutIfNeeded()
                }
            }
            guard animated else { return }

            // Animate only cell contents so the table's scroll position stays under the drag's control.
            let movingUp = destination.row < source.row
            let shiftedRows = movingUp ? (destination.row + 1)...source.row : source.row...(destination.row - 1)
            let shift = movingUp ? -table.rowHeight : table.rowHeight
            for index in table.indexPathsForVisibleRows ?? [] where shiftedRows.contains(index.row) {
                guard let cell = table.cellForRow(at: index) else { continue }
                let translation = cell.accessibilityIdentifier.flatMap { translations[$0] } ?? 0
                let slide = CABasicAnimation(keyPath: "transform.translation.y")
                slide.fromValue = shift + translation
                slide.toValue = 0
                slide.duration = 0.16
                slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                cell.contentView.layer.add(slide, forKey: Self.rowSlideKey)
            }
        }
    }

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
        private struct Drag {
            let originalOrder: [String]
            let source: IndexPath
            let preview: UIView
            let grabOffset: CGFloat
            var destination: IndexPath
            var touchY: CGFloat

            var trackID: String { originalOrder[source.row] }
        }

        private static let handleWidth: CGFloat = 56
        private var panel: PlayerQueuePanel
        private var rendered: PlayerQueuePanel?
        private var trackIDs: [String] = []
        private var hasPositioned = false
        private var drag: Drag?
        private var scrollLink: CADisplayLink?
        private weak var dragTable: UITableView?

        init(panel: PlayerQueuePanel) {
            self.panel = panel
        }

        func update(_ panel: PlayerQueuePanel, in table: UITableView) {
            self.panel = panel
            // The table previews the new order locally until the drop commits.
            guard drag == nil else { return }
            let previous = rendered
            rendered = panel
            if trackIDs != panel.queue.trackIDs || table.rowHeight != panel.rowHeight {
                table.rowHeight = panel.rowHeight
                trackIDs = panel.queue.trackIDs
                table.reloadData()
            } else if previous?.queue != panel.queue || previous?.isPlaying != panel.isPlaying
                        || previous?.reduceMotion != panel.reduceMotion
                        || previous?.entries != panel.entries || previous?.locale != panel.locale
                        || previous?.layoutDirection != panel.layoutDirection || previous?.rowInsets != panel.rowInsets
                        || previous?.colors != panel.colors || previous?.colorScheme != panel.colorScheme {
                for index in table.indexPathsForVisibleRows ?? [] {
                    if let cell = table.cellForRow(at: index) { configure(cell, at: index, in: table) }
                }
            }
            if !hasPositioned, !trackIDs.isEmpty {
                hasPositioned = true
                let current = panel.queue.currentIndex
                if trackIDs.indices.contains(current), current > 0 {
                    table.layoutIfNeeded()
                    table.scrollToRow(at: IndexPath(row: current, section: 0), at: .top, animated: false)
                }
            }
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { trackIDs.count }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "track", for: indexPath)
            cell.contentView.layer.removeAnimation(forKey: Viewport.rowSlideKey)
            configure(cell, at: indexPath, in: tableView)
            return cell
        }

        private func configure(_ cell: UITableViewCell, at index: IndexPath, in table: UITableView) {
            let trackID = trackIDs[index.row]
            let state = rendered ?? panel
            let entry = state.entries[trackID]
            let isCurrent = state.queue.currentTrackID == trackID
            let title = entry?.title ?? String(localized: "player_queue_unknown_track", locale: state.locale)
            cell.contentConfiguration = UIHostingConfiguration {
                PlayerQueueRow(title: title, entry: entry, isCurrent: isCurrent, isPlaying: state.isPlaying,
                               reduceMotion: state.reduceMotion, rowInsets: state.rowInsets,
                               showsHandle: trackIDs.count > 1, handleWidth: Self.handleWidth)
                    .id(trackID)
                    .environment(\.layoutDirection, state.layoutDirection)
            }
            .margins(.all, 0)
            cell.backgroundColor = .clear
            cell.contentView.alpha = drag?.trackID == trackID ? 0 : 1
            cell.selectionStyle = .none
            cell.isAccessibilityElement = true
            cell.accessibilityIdentifier = "playerQueue.\(trackID)"
            cell.accessibilityLabel = [title, entry?.artist].compactMap { $0 }.joined(separator: ", ")
            cell.accessibilityValue = isCurrent ? String(localized: "player_queue_current", locale: state.locale) : nil
            cell.accessibilityTraits = isCurrent ? [.button, .selected] : .button
            cell.accessibilityCustomActions = [-1, 1].compactMap { step in
                guard trackIDs.indices.contains(index.row + step) else { return nil }
                let label: LocalizedStringResource = step < 0 ? "player_queue_move_up" : "player_queue_move_down"
                var localized = label
                localized.locale = state.locale
                return UIAccessibilityCustomAction(name: String(localized: localized)) { [weak self, weak table] _ in
                    guard let self, self.drag == nil, let table, let source = self.trackIDs.firstIndex(of: trackID),
                          self.move(from: source, to: source + step) else { return false }
                    table.moveRow(at: IndexPath(row: source, section: 0), to: IndexPath(row: source + step, section: 0))
                    return true
                }
            }
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: false)
            guard drag == nil else { return }
            panel.playback.select(trackIDs[indexPath.row])
        }

        func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
            -> UISwipeActionsConfiguration? {
            let trackID = trackIDs[indexPath.row]
            let remove = UIContextualAction(style: .destructive,
                                            title: String(localized: "track_context_remove_from_queue", locale: panel.locale)) {
                [weak self] _, _, complete in
                guard let self, self.drag == nil else { complete(false); return }
                self.panel.playback.remove(trackID)
                complete(true)
            }
            remove.image = UIImage(systemName: "minus.circle")
            return UISwipeActionsConfiguration(actions: [remove])
        }

        private func isReorderHandle(_ point: CGPoint, in table: UITableView) -> Bool {
            guard trackIDs.count > 1 else { return false }
            let distanceFromTrailing = panel.layoutDirection == .rightToLeft
                ? point.x - table.bounds.minX : table.bounds.maxX - point.x
            return distanceFromTrailing <= Self.handleWidth + panel.rowInsets.trailing
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard drag == nil, let table = gestureRecognizer.view as? UITableView else { return false }
            let point = touch.location(in: table)
            return table.indexPathForRow(at: point) != nil && isReorderHandle(point, in: table)
        }

        func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                       point: CGPoint) -> UIContextMenuConfiguration? {
            guard drag == nil, trackIDs.indices.contains(indexPath.row), !isReorderHandle(point, in: tableView),
                  let syncModel = panel.syncModel else { return nil }
            let trackID = trackIDs[indexPath.row]
            guard let entry = panel.entries[trackID] else { return nil }
            let state = panel
            let traits = tableView.traitCollection
            return UIContextMenuConfiguration(identifier: trackID as NSString) {
                let preview = DiscCardMenuPreview(title: entry.title, subtitle: entry.artist, artworkURL: entry.artworkURL)
                    .background(state.colors.card)
                    .environment(\.airmedyColors, state.colors)
                    .environment(\.colorScheme, state.colorScheme)
                    .environment(\.layoutDirection, state.layoutDirection)
                let controller = UIHostingController(rootView: preview)
                controller.view.backgroundColor = UIColor(state.colors.card)
                controller.preferredContentSize = controller.sizeThatFits(in: UIView.layoutFittingExpandedSize)
                return controller
            } actionProvider: { [weak self] _ in
                let deferred = UIDeferredMenuElement.uncached { completion in
                    Task { @MainActor in
                        guard let self else { completion([]); return }
                        do {
                            let context = try await syncModel.trackMenuContext(trackID: trackID)
                            guard let context, self.panel.queue.trackIDs.contains(trackID) else { completion([]); return }
                            completion(self.trackMenuItems(context.track, isFavorite: context.isFavorite, traits: traits))
                        } catch {
                            Log.sync.error("Unable to load queue track menu: \(String(describing: error))")
                            completion([])
                        }
                    }
                }
                return UIMenu(children: [deferred])
            }
        }

        func tableView(_ tableView: UITableView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration)
            -> UITargetedPreview? {
            liftPreview(for: configuration, in: tableView)
        }

        func tableView(_ tableView: UITableView, previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration)
            -> UITargetedPreview? {
            liftPreview(for: configuration, in: tableView)
        }

        private func liftPreview(for configuration: UIContextMenuConfiguration, in table: UITableView) -> UITargetedPreview? {
            guard let trackID = configuration.identifier as? String, let row = trackIDs.firstIndex(of: trackID),
                  let cell = table.cellForRow(at: IndexPath(row: row, section: 0)), cell.window != nil else { return nil }
            return Viewport.menuLiftPreview(for: cell.contentView)
        }

        private func trackMenuItems(_ track: LibraryDetailTrack, isFavorite: Bool, traits: UITraitCollection) -> [UIMenuElement] {
            let state = panel
            let playback = state.playback
            let queueActions = LibraryDetailTrackActions.queueActions(for: track.id, in: playback.snapshot.queue, isQueueRow: true)
            let menu = state.$menu
            let iconColor = UIColor.label.resolvedColor(with: traits)

            func action(_ title: LocalizedStringResource, _ symbol: String, destructive: Bool = false,
                        perform: @escaping () -> Void) -> UIAction {
                var title = title
                title.locale = state.locale
                let color = destructive ? UIColor.systemRed.resolvedColor(with: traits) : iconColor
                let icon = UIImage(systemName: symbol)?.withTintColor(color, renderingMode: .alwaysOriginal)
                return UIAction(title: String(localized: title), image: icon, attributes: destructive ? .destructive : []) { _ in
                    perform()
                }
            }

            var sections: [UIMenuElement] = []
            if queueActions.remove {
                sections.append(UIMenu(options: .displayInline, children: [
                    action("track_context_remove_from_queue", "minus.circle", destructive: true) {
                        guard playback.snapshot.queue.currentTrackID != track.id else { return }
                        playback.remove(track.id)
                    }
                ]))
            }
            var trackActions: [UIMenuElement] = []
            if queueActions.playNext {
                trackActions.append(action("track_context_play_next", "text.line.first.and.arrowtriangle.forward") {
                    playback.playNext([track.id])
                })
            }
            trackActions.append(action("track_context_track_info", "info.circle") { menu.wrappedValue.sheet = .info(track.id) })
            if state.lyrics != nil {
                trackActions.append(action("track_context_find_lyrics", "magnifyingglass") {
                    let snapshot = playback.snapshot
                    let duration = snapshot.queue.currentTrackID == track.id && snapshot.duration > 0
                        ? snapshot.duration : Double(track.duration)
                    menu.wrappedValue.sheet = .lyrics(FindLyricsTrack(id: track.id, title: track.title, artist: track.lyricsArtist,
                                                                     durationSeconds: duration))
                })
            }
            sections.append(UIMenu(options: .displayInline, children: trackActions))
            if let syncModel = state.syncModel {
                sections.append(UIMenu(options: .displayInline, children: [
                    action(isFavorite ? "track_context_remove_from_favorites" : "track_context_add_to_favorites",
                           isFavorite ? "star.slash" : "star") {
                        LibraryTrackMenuState.updateMembership(syncModel, trackID: track.id, playlistID: LibraryPlaylist.favoritesID,
                                                               isMember: !isFavorite, menu: menu)
                    },
                    action("track_context_add_to_playlist", "text.badge.plus") { menu.wrappedValue.sheet = .playlist(track.id) }
                ]))
            }
            if state.router != nil {
                var destinations: [UIMenuElement] = []
                if let albumID = track.links.albumID {
                    destinations.append(action("track_context_go_to_album", "opticaldisc") { state.onNavigate(.album(albumID)) })
                }
                let artists = track.links.artists
                if artists.count == 1, let artist = artists.first {
                    destinations.append(action("track_context_go_to_artist", "person") { state.onNavigate(.artist(artist)) })
                } else if !artists.isEmpty {
                    let choices = artists.map { artist in
                        UIAction(title: artist.name) { _ in state.onNavigate(.artist(artist)) }
                    }
                    let image = UIImage(systemName: "person.2")?.withTintColor(iconColor, renderingMode: .alwaysOriginal)
                    destinations.append(UIMenu(title: String(localized: "track_context_go_to_artists", locale: state.locale),
                                               image: image, children: choices))
                }
                if !destinations.isEmpty { sections.append(UIMenu(options: .displayInline, children: destinations)) }
            }
            return sections
        }

        @objc func handleReorder(_ gesture: UILongPressGestureRecognizer) {
            guard let table = gesture.view as? UITableView, let viewport = table.superview as? Viewport else { return }
            let point = gesture.location(in: viewport)
            switch gesture.state {
            case .began:
                beginReorder(in: viewport, at: point)
            case .changed:
                drag?.touchY = point.y
            case .ended:
                drag?.touchY = point.y
                let speed = PlayerQueueDragGeometry.scrollSpeed(touchY: point.y, height: viewport.bounds.height)
                updateDrag(in: table, scrollSpeed: speed)
                finishReorder(in: table, commit: true)
            case .cancelled, .failed:
                finishReorder(in: table, commit: false)
            default:
                break
            }
        }

        private func beginReorder(in viewport: Viewport, at point: CGPoint) {
            let table = viewport.table
            guard let source = table.indexPathForRow(at: viewport.convert(point, to: table)),
                  let cell = table.cellForRow(at: source),
                  let content = cell.contentView.snapshotView(afterScreenUpdates: false) else { return }
            table.setContentOffset(table.contentOffset, animated: false)
            let preview = viewport.showDragPreview(content, forRow: table.rectForRow(at: source))
            cell.contentView.alpha = 0

            drag = Drag(originalOrder: trackIDs, source: source, preview: preview,
                        grabOffset: point.y - preview.frame.minY, destination: source, touchY: point.y)
            dragTable = table
            let link = CADisplayLink(target: self, selector: #selector(scrollDrag(_:)))
            link.add(to: .main, forMode: .common)
            scrollLink = link
            UISelectionFeedbackGenerator().selectionChanged()
            panel.onReorderDragChanged(true)
        }

        @objc private func scrollDrag(_ link: CADisplayLink) {
            guard let table = dragTable, let drag else { return }
            let speed = PlayerQueueDragGeometry.scrollSpeed(touchY: drag.touchY,
                                                            height: table.superview?.bounds.height ?? table.bounds.height)
            if speed != 0 {
                // The bottom inset hides the table's part below the panel at rest.
                let bottom = max(0, table.contentSize.height + table.contentInset.bottom - table.bounds.height)
                let y = table.contentOffset.y + speed * (link.targetTimestamp - link.timestamp)
                let offset = min(max(y, 0), bottom)
                if offset != table.contentOffset.y {
                    table.contentOffset.y = offset
                }
            }
            updateDrag(in: table, scrollSpeed: speed)
        }

        private func updateDrag(in table: UITableView, scrollSpeed: CGFloat) {
            guard let drag, let viewport = drag.preview.superview as? Viewport else { return }
            let frame = PlayerQueueDragGeometry.rowFrame(touchY: drag.touchY, grabOffset: drag.grabOffset,
                                                         height: drag.preview.bounds.height, in: viewport.bounds)
            drag.preview.frame.origin = frame.origin
            let center = viewport.convert(CGPoint(x: frame.midX, y: frame.midY), to: table)
            guard let target = table.indexPathForRow(at: center) else { return }
            let midpoint = table.rectForRow(at: target).midY
            guard PlayerQueueDragGeometry.canMove(from: drag.destination.row, to: target.row, centerY: center.y,
                                                  targetMidY: midpoint, scrollSpeed: scrollSpeed) else { return }

            self.drag?.destination = target
            let moved = trackIDs.remove(at: drag.destination.row)
            trackIDs.insert(moved, at: target.row)
            if scrollSpeed == 0 {
                table.moveRow(at: drag.destination, to: target)
            } else {
                viewport.moveRowDuringAutoscroll(from: drag.destination, to: target, animated: !panel.reduceMotion)
            }
        }

        private func finishReorder(in table: UITableView, commit: Bool) {
            guard let drag else { return }
            let moved = drag.source != drag.destination
            let committed = commit && moved && panel.playback.moveQueueTrack(from: drag.source.row, to: drag.destination.row,
                                                                              in: drag.originalOrder)
            stopReordering()
            if moved, !committed {
                trackIDs = drag.originalOrder
                table.moveRow(at: drag.destination, to: drag.source)
            }
            let row = committed ? drag.destination : drag.source
            table.cellForRow(at: row)?.contentView.alpha = 1
            revealDroppedRow(row, in: table)
            panel.onReorderDragChanged(false)
        }

        /// Scrolls the dropped row into the panel's resting area while the controls slide back up.
        private func revealDroppedRow(_ row: IndexPath, in table: UITableView) {
            guard let viewport = table.superview as? Viewport, viewport.restingHeight > 0 else { return }
            let rect = table.rectForRow(at: row)
            guard let target = PlayerQueueDragGeometry.revealOffset(
                rowMinY: rect.minY, rowMaxY: rect.maxY, offset: table.contentOffset.y, visible: viewport.restingHeight
            ) else { return }
            let offset = CGPoint(x: table.contentOffset.x, y: target)
            guard !panel.reduceMotion else {
                table.contentOffset = offset
                return
            }
            // Matches the controls' return in FullScreenPlayerView.
            let timing = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.4, y: 0), controlPoint2: CGPoint(x: 0.2, y: 1))
            let animator = UIViewPropertyAnimator(duration: 0.28, timingParameters: timing)
            animator.addAnimations { table.contentOffset = offset }
            animator.startAnimation()
        }

        func stopReordering() {
            drag?.preview.removeFromSuperview()
            drag = nil
            scrollLink?.invalidate()
            scrollLink = nil
            dragTable = nil
        }

        private func move(from source: Int, to destination: Int) -> Bool {
            let order = trackIDs
            guard panel.playback.moveQueueTrack(from: source, to: destination, in: order) else { return false }
            trackIDs = panel.playback.snapshot.queue.trackIDs
            return true
        }
    }
}

private struct PlayerQueueRow: View {
    let title: String
    let entry: QueueEntry?
    let isCurrent: Bool
    let isPlaying: Bool
    let reduceMotion: Bool
    let rowInsets: EdgeInsets
    let showsHandle: Bool
    let handleWidth: CGFloat

    var body: some View {
        let artworkShape = RoundedRectangle(cornerRadius: 7)

        HStack(spacing: 10) {
            LocalArtworkImage(url: entry?.artworkURL, maxPixelSize: 144) {
                ZStack {
                    Rectangle().fill(.white.opacity(0.1))
                    Image(systemName: "music.note")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 44, height: 44)
            .overlay {
                if isCurrent {
                    Color.black.opacity(0.52)
                    PlayerQueuePlayingBars(isPlaying: isPlaying, reduceMotion: reduceMotion)
                        .frame(width: 10, height: 12)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(artworkShape)
            .overlay {
                artworkShape.strokeBorder(AirmedyColors.dark.borderGlass, lineWidth: 1)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                if let entry {
                    Text(verbatim: entry.artist)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsHandle {
                Image(systemName: "line.3.horizontal")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(width: handleWidth, alignment: .trailing)
            }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 4)
        .padding(rowInsets)
        .accessibilityHidden(true)
    }
}

private struct PlayerQueuePlayingBars: UIViewRepresentable {
    let isPlaying: Bool
    let reduceMotion: Bool

    func makeUIView(context: Context) -> PlayerQueuePlayingBarsView { PlayerQueuePlayingBarsView() }

    func updateUIView(_ view: PlayerQueuePlayingBarsView, context: Context) {
        view.setPlayback(isPlaying: isPlaying, reduceMotion: reduceMotion)
    }
}

final class PlayerQueuePlayingBarsView: UIView {
    private static let scaleKey = "transform.scale.y"
    private static let riseKey = "rise"
    private static let rest: CGFloat = 0.3
    private static let rhythms: [(start: CGFloat, peak: CGFloat, duration: CFTimeInterval)] = [
        (0.3, 0.8, 0.8), (1.0, 0.4, 0.6), (0.6, 0.9, 0.7),
    ]
    private let bars = (0..<3).map { _ in CALayer() }
    private var isPlaying = false
    private var reduceMotion = false

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: 2, height: 12)
            bar.anchorPoint = CGPoint(x: 0, y: 1)
            bar.position = CGPoint(x: CGFloat(index * 4), y: 12)
            bar.backgroundColor = UIColor.white.cgColor
            bar.transform = CATransform3DMakeScale(1, Self.rest, 1)
            layer.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateMotion()
    }

    func setPlayback(isPlaying: Bool, reduceMotion: Bool) {
        guard self.isPlaying != isPlaying || self.reduceMotion != reduceMotion else { return }
        self.isPlaying = isPlaying
        self.reduceMotion = reduceMotion
        updateMotion()
    }

    private func updateMotion() {
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        for (bar, rhythm) in zip(bars, Self.rhythms) {
            guard window != nil, !reduceMotion else {
                bar.removeAllAnimations()
                continue
            }
            let isLooping = bar.animation(forKey: Self.scaleKey) is CAKeyframeAnimation
            guard isPlaying != isLooping else { continue }

            let transition = CABasicAnimation(keyPath: Self.scaleKey)
            transition.fromValue = bar.presentation()?.transform.m22 ?? Self.rest
            transition.toValue = isPlaying ? rhythm.start : Self.rest
            transition.duration = isPlaying ? 0.22 : 0.4
            transition.timingFunction = ease
            if isPlaying {
                transition.beginTime = bar.convertTime(CACurrentMediaTime(), from: nil)
                bar.add(transition, forKey: Self.riseKey)

                let loop = CAKeyframeAnimation(keyPath: Self.scaleKey)
                loop.values = [rhythm.start, rhythm.peak, rhythm.start]
                loop.timingFunctions = [ease, ease]
                loop.beginTime = transition.beginTime + transition.duration
                loop.duration = rhythm.duration
                loop.repeatCount = .infinity
                bar.add(loop, forKey: Self.scaleKey)
            } else {
                bar.removeAnimation(forKey: Self.riseKey)
                bar.add(transition, forKey: Self.scaleKey)
            }
        }
    }
}
