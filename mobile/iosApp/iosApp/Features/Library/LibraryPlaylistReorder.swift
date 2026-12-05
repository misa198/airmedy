import SwiftUI
import UIKit

/// One vertical drag of a playlist row. Offsets are clamped to the track list,
/// so the dragged row never leaves the rows above the first or below the last track.
struct LibraryPlaylistReorderDrag: Equatable {
    let trackID: String
    let startIndex: Int
    let trackIDs: [String]
    /// Row heights by index, captured when the drag starts.
    let heights: [CGFloat]
    var translation: CGFloat = 0
    /// Content scrolled by auto-scroll since the drag started.
    var scrollDelta: CGFloat = 0

    init(trackID: String, trackIDs: [String], heights: [CGFloat]) {
        self.trackID = trackID
        self.trackIDs = trackIDs
        self.heights = heights
        startIndex = trackIDs.firstIndex(of: trackID) ?? 0
    }

    var minOffset: CGFloat { -heights.prefix(startIndex).reduce(0, +) }
    var maxOffset: CGFloat { heights.dropFirst(startIndex + 1).reduce(0, +) }
    var offset: CGFloat { min(max(translation + scrollDelta, minOffset), maxOffset) }

    /// The slot the row lands in: it passes a neighbor once it covers half of that neighbor.
    var targetIndex: Int {
        var index = startIndex
        var remaining = offset
        while remaining > 0, index + 1 < heights.count, remaining > heights[index + 1] / 2 {
            remaining -= heights[index + 1]
            index += 1
        }
        while remaining < 0, index > 0, -remaining > heights[index - 1] / 2 {
            remaining += heights[index - 1]
            index -= 1
        }
        return index
    }

    /// Whether the row already rests at the list edge it would move toward.
    func reachesEdge(movingDown: Bool) -> Bool {
        movingDown ? translation + scrollDelta >= maxOffset : translation + scrollDelta <= minOffset
    }

    /// The vertical offset of the row at `index` while this drag is active.
    func rowOffset(at index: Int) -> CGFloat {
        if index == startIndex { return offset }
        let target = targetIndex
        let height = heights[startIndex]
        if startIndex < index, index <= target { return -height }
        if target <= index, index < startIndex { return height }
        return 0
    }

    var reorderedIDs: [String] {
        var ids = trackIDs
        ids.remove(at: startIndex)
        ids.insert(trackID, at: targetIndex)
        return ids
    }
}

/// Holds scroll and finger positions without rerendering the detail on every scroll frame.
@MainActor
final class LibraryPlaylistReorderScroll {
    var contentOffset: CGFloat = 0
    var geometry: ScrollGeometry?
    /// The scroll view's frame in global coordinates; finger positions are measured against it.
    var viewportFrame: CGRect = .zero
    /// Global finger positions: where the row was lifted, and where the finger is now.
    var liftY: CGFloat?
    var fingerY: CGFloat?
    /// The held row's height. The handle sits at the row's vertical center.
    var rowHeight: CGFloat = 0

    private static let edge: CGFloat = 64
    /// Points per second at full speed, as in the queue.
    private static let maxSpeed: CGFloat = 520
    /// A row lifted while already crossing an edge scrolls only after moving this far toward it.
    static let autoScrollSlop: CGFloat = 8

    func record(_ geometry: ScrollGeometry) {
        self.geometry = geometry
        contentOffset = geometry.contentOffset.y
    }

    /// The auto-scroll step for `elapsed` seconds. Scrolling starts only once the held row is pushed
    /// past the visible area's edge, ramps up with the overlap, and stops at the scrollable range.
    /// A short list rests inside any edge band, so a band around the edge would scroll on its own.
    func nextStep(elapsed: TimeInterval) -> CGFloat {
        guard let geometry, let globalY = fingerY, let globalLift = liftY, viewportFrame.height > 0 else { return 0 }
        let fingerY = globalY - viewportFrame.minY
        let lift = globalLift - viewportFrame.minY
        let visibleTop = geometry.contentInsets.top
        let visibleBottom = geometry.containerSize.height - geometry.contentInsets.bottom
        let halfRow = rowHeight / 2
        let downStart = max(visibleBottom - halfRow, lift + Self.autoScrollSlop)
        let upStart = min(visibleTop + halfRow, lift - Self.autoScrollSlop)
        let fraction: CGFloat = if fingerY > downStart {
            min(1, (fingerY - downStart) / Self.edge)
        } else if fingerY < upStart {
            -min(1, (upStart - fingerY) / Self.edge)
        } else {
            0
        }
        let speed = fraction * Self.maxSpeed * CGFloat(elapsed)
        let lowest = -geometry.contentInsets.top
        let highest = max(lowest, geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height)
        return min(max(contentOffset + speed, lowest), highest) - contentOffset
    }

    /// `ScrollPosition` positions content from its top inset.
    func scroll(by step: CGFloat, position: inout ScrollPosition) {
        contentOffset += step
        position.scrollTo(y: contentOffset + (geometry?.contentInsets.top ?? 0))
    }
}

/// Track rows with a drag handle. Holding the handle lifts the row, as in the queue; it then
/// drags only vertically, within the track list.
struct LibraryPlaylistReorderRows: View {
    @Environment(\.airmedyColors) private var colors

    let tracks: [LibraryDetailTrack]
    let trackIDs: [String]
    @Binding var drag: LibraryPlaylistReorderDrag?
    let scroll: LibraryPlaylistReorderScroll
    let onDrop: (LibraryPlaylistReorderDrag) -> Void

    @State private var rowHeights: [String: CGFloat] = [:]
    /// The global y where the hold completed; translations are measured from it.
    @State private var liftY: CGFloat?

    var body: some View {
        let tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ForEach(Array(trackIDs.enumerated()), id: \.element) { index, trackID in
            if let track = tracksByID[trackID] {
                row(track, index: index)
            }
        }
        if !trackIDs.isEmpty { Divider() }
    }

    private func row(_ track: LibraryDetailTrack, index: Int) -> some View {
        let isDragged = drag?.trackID == track.id
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                LibraryArtworkRowLabel(title: track.title, subtitle: track.artists, artworkURL: track.artworkURL)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "line.3.horizontal")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isDragged ? colors.textMain : colors.textMuted)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
                    .gesture(PlaylistReorderPress { state, y in handlePress(state, y: y, trackID: track.id) })
                    .accessibilityLabel(Text("playlist_reorder_drag_handle"))
            }
            .padding(.vertical, 6)
        }
        .background {
            if isDragged {
                Rectangle()
                    .fill(colors.glassElevated)
                    .overlay { Rectangle().strokeBorder(colors.borderGlass) }
                    .padding(.horizontal, -12)
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { rowHeights[track.id] = $0 }
        .offset(y: drag?.rowOffset(at: index) ?? 0)
        .zIndex(isDragged ? 1 : 0)
        .animation(isDragged ? nil : .smooth(duration: 0.22), value: drag?.targetIndex)
        .accessibilityIdentifier("library.playlist.reorder.track.\(track.id)")
    }

    private func handlePress(_ state: UIGestureRecognizer.State, y: CGFloat, trackID: String) {
        switch state {
        case .began:
            guard drag == nil else { return }
            let fallback = rowHeights[trackID] ?? 56
            liftY = y
            scroll.liftY = y
            scroll.fingerY = y
            scroll.rowHeight = fallback
            drag = LibraryPlaylistReorderDrag(trackID: trackID, trackIDs: trackIDs,
                                              heights: trackIDs.map { rowHeights[$0] ?? fallback })
            ReorderHaptics.lift()
        case .changed:
            guard drag?.trackID == trackID, let liftY else { return }
            scroll.fingerY = y
            drag?.translation = y - liftY
        case .ended:
            guard drag?.trackID == trackID else { return }
            reset()
            if let finished = drag { onDrop(finished) }
        case .cancelled, .failed:
            guard drag?.trackID == trackID else { return }
            reset()
            withAnimation(.smooth(duration: 0.22)) { drag = nil }
        default:
            break
        }
    }

    private func reset() {
        scroll.fingerY = nil
        scroll.liftY = nil
        liftY = nil
    }
}

/// A hold on the handle, as in the queue; moving before the hold completes scrolls the list instead.
private struct PlaylistReorderPress: UIGestureRecognizerRepresentable {
    let onEvent: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.allowableMovement = 8
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        onEvent(recognizer.state, recognizer.location(in: nil).y)
    }
}
