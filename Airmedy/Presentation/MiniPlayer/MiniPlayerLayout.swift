import CoreGraphics
import Foundation
import Observation

/// Control mode is explicit: opening a panel never turns compact controls into a square.
@Observable
final class MiniPlayerLayout {
    enum Mode: String, Codable { case compact, normal }
    enum Panel { case lyrics, queue }
    var selectedPanel: Panel = .lyrics
    var isPinned = false
    var mode: Mode = .normal
    var panelHeight: CGFloat = 0
    var resizeEdge: MiniPlayerGeometry.Edge?
    var controlResizeOrigin: Mode?
    private var checkpointPanelHeight: CGFloat?
    private var closingPanelHeight: CGFloat = 0

    var panelOpen: Bool { panelHeight > 0 }

    private var keepsPanelHeight: Bool {
        guard let resizeEdge else { return false }
        return resizeEdge != .bottom
    }

    func controlHeight(width: CGFloat) -> CGFloat { mode == .compact ? 155 : width }

    func beginResize(_ edge: MiniPlayerGeometry.Edge) {
        resizeEdge = edge
        controlResizeOrigin = edge == .bottom && !panelOpen ? mode : nil
    }

    func showsControlTransition(in size: CGSize) -> Bool {
        controlResizeOrigin != nil && !panelOpen && size.height > 155
            && (size.height < size.width || (mode == .compact && controlResizeOrigin == .compact))
    }

    func displayedControlMode(in size: CGSize) -> Mode {
        // At the drag minimum, render compact before mouse-up commits the mode.
        if controlResizeOrigin != nil && !panelOpen && size.height <= 155 { return .compact }
        return mode
    }

    func displayedPanelHeight(in size: CGSize) -> CGFloat {
        if keepsPanelHeight { return panelHeight }
        if controlResizeOrigin == .compact && !panelOpen { return 0 }
        if showsControlTransition(in: size) { return 0 }
        return max(0, size.height - controlHeight(width: size.width))
    }

    func hasReachedLyricsHeight(_ displayedHeight: CGFloat) -> Bool {
        panelOpen && (resizeEdge != nil || displayedHeight >= panelHeight - 0.5)
    }

    func showsLyricsBackground(at displayedHeight: CGFloat) -> Bool {
        selectedPanel == .lyrics && displayedHeight > 0
    }

    func panelViewportHeight(at displayedHeight: CGFloat) -> CGFloat {
        if resizeEdge != nil { return displayedHeight }
        return max(displayedHeight, panelOpen ? panelHeight : closingPanelHeight)
    }

    func finishResize(_ frame: CGRect, screen: CGRect, bottom: Bool) -> CGRect {
        defer { resizeEdge = nil }
        let compactControlResize = bottom && mode == .compact && !panelOpen
        if bottom && !panelOpen {
            if frame.height <= 220 || frame.maxY - screen.minY < frame.width {
                mode = .compact
            } else if frame.height >= frame.width {
                mode = .normal
            }
        }
        let control = controlHeight(width: frame.width)
        let remaining = compactControlResize ? 0 : (keepsPanelHeight ? panelHeight : frame.height - control)
        closingPanelHeight = max(0, remaining)
        panelHeight = remaining >= 200 ? remaining : 0
        if panelOpen { checkpointPanelHeight = panelHeight }
        return fitted(frame, height: control + panelHeight, screen: screen)
    }

    func selectPanel(_ panel: Panel, frame: CGRect, screen: CGRect) -> CGRect {
        let switchesPanel = panelOpen && selectedPanel != panel
        selectedPanel = panel
        return switchesPanel ? frame : togglePanel(frame, screen: screen)
    }

    func togglePanel(_ frame: CGRect, screen: CGRect) -> CGRect {
        controlResizeOrigin = nil
        let control = controlHeight(width: frame.width)
        if panelOpen {
            closingPanelHeight = max(panelHeight, frame.height - control)
            panelHeight = 0
        } else {
            guard screen.height >= control + 200 else { return frame }
            panelHeight = min(checkpointPanelHeight ?? frame.width, screen.height - control)
        }
        return fitted(frame, height: control + panelHeight, screen: screen)
    }

    private func fitted(_ frame: CGRect, height: CGFloat, screen: CGRect) -> CGRect {
        let top = min(screen.maxY, max(frame.maxY, screen.minY + height))
        return CGRect(x: frame.minX, y: top - height, width: frame.width, height: height)
    }
}

struct MiniPlayerPlacement: Codable {
    let mode: MiniPlayerLayout.Mode
    var isPinned: Bool
    let displayID: UInt32
    let topLeft: CGPoint
    let width: CGFloat

    var isValid: Bool {
        topLeft.x.isFinite && topLeft.y.isFinite && width.isFinite && (320...600).contains(width)
    }

    func restoredFrame(on displays: [(id: UInt32, area: CGRect)], panelHeight: CGFloat = 0) -> CGRect? {
        guard let primary = displays.first else { return nil }
        let saved = displays.first { $0.id == displayID }
        let area = saved?.area ?? primary.area
        let width = min(width, area.width, mode == .normal ? area.height : width)
        let controls = mode == .compact ? 155 : width
        let availablePanelHeight = area.height - controls
        let height = controls + (availablePanelHeight >= 200 ? min(panelHeight, availablePanelHeight) : 0)
        let x = saved == nil ? area.midX - width / 2 : area.minX + topLeft.x
        let top = saved == nil ? area.midY + height / 2 : area.maxY - topLeft.y
        return CGRect(x: min(max(x, area.minX), area.maxX - width),
                      y: max(area.minY, min(top, area.maxY) - height),
                      width: width, height: height)
    }
}

/// AppKit coordinates: only the bottom edge changes panel height.
struct MiniPlayerGeometry {
    struct Edge: OptionSet {
        let rawValue: Int
        static let left = Edge(rawValue: 1)
        static let right = Edge(rawValue: 2)
        static let bottom = Edge(rawValue: 4)
        static let top = Edge(rawValue: 8)

        var isCorner: Bool {
            (contains(.left) || contains(.right)) && (contains(.top) || contains(.bottom))
        }
    }

    static func resizeEdge(at pointer: CGPoint, frame: CGRect) -> Edge {
        guard !frame.contains(pointer) else { return [] }
        let corner: CGFloat = 24
        var edge: Edge = []
        if pointer.x <= frame.minX { edge.insert(.left) }
        if pointer.x >= frame.maxX { edge.insert(.right) }
        if pointer.y <= frame.minY { edge.insert(.bottom) }
        if pointer.y >= frame.maxY { edge.insert(.top) }
        if edge == .left || edge == .right {
            if pointer.y < frame.minY + corner { edge.insert(.bottom) }
            if pointer.y > frame.maxY - corner { edge.insert(.top) }
        } else if edge == .top || edge == .bottom {
            if pointer.x < frame.minX + corner { edge.insert(.left) }
            if pointer.x > frame.maxX - corner { edge.insert(.right) }
        }
        return edge
    }

    /// Only called after AppKit has started border resizing, never for content hover or clicks.
    static func nativeResizeEdge(at pointer: CGPoint, frame: CGRect) -> Edge {
        if !frame.contains(pointer) { return resizeEdge(at: pointer, frame: frame) }
        let left = pointer.x - frame.minX, right = frame.maxX - pointer.x
        let bottom = pointer.y - frame.minY, top = frame.maxY - pointer.y
        var border = pointer
        if min(left, right) < min(bottom, top) {
            border.x = left < right ? frame.minX - 1 : frame.maxX + 1
        } else {
            border.y = bottom < top ? frame.minY - 1 : frame.maxY + 1
        }
        return resizeEdge(at: border, frame: frame)
    }

    static func resize(_ start: CGRect, edge: Edge, delta: CGSize, screen: CGRect,
                       mode: MiniPlayerLayout.Mode = .normal, panelHeight: CGFloat = 0) -> CGRect {
        let maxHeight = edge.contains(.top) ? screen.maxY - start.minY : start.maxY - screen.minY
        var size = start.size
        if edge == .bottom {
            let limit = mode == .compact && panelHeight == 0 ? min(maxHeight, start.width) : maxHeight
            size.height = min(limit, max(155, start.height - delta.height))
        } else {
            let maxWidth = edge.contains(.left) ? start.maxX - screen.minX : screen.maxX - start.minX
            let horizontalDelta = edge.contains(.left) ? -delta.width : delta.width
            let verticalDelta = edge.contains(.top) ? delta.height : -delta.height
            let widthDelta: CGFloat
            if mode == .compact && panelHeight == 0 && edge != .top {
                widthDelta = horizontalDelta
            } else {
                widthDelta = edge.isCorner
                    ? (abs(horizontalDelta) >= abs(verticalDelta) ? horizontalDelta : verticalDelta)
                    : (edge == .top ? delta.height : horizontalDelta)
            }
            let heightLimitedWidth = mode == .compact ? CGFloat.greatestFiniteMagnitude : maxHeight - panelHeight
            size.width = min(min(600, maxWidth, heightLimitedWidth), max(320, start.width + widthDelta))
            size.height = (mode == .compact ? 155 : size.width) + panelHeight
        }
        return CGRect(x: edge.contains(.left) ? start.maxX - size.width : start.minX,
                      y: edge.contains(.top) ? start.minY : start.maxY - size.height,
                      width: size.width, height: size.height)
    }
}

