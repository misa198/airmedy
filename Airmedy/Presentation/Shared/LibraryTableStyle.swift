import AppKit
import SwiftUI

extension Track {
    nonisolated var releaseYear: Int { Int(releaseDate.prefix(4)) ?? 0 }
}

extension Album {
    nonisolated var releaseYear: Int { Int(releaseDate.prefix(4)) ?? 0 }
}

enum LibraryTableStyle {
    static let rowHeight: CGFloat = 56
    static let compactRowHeight: CGFloat = 36
    static let headerHeight: CGFloat = 40
    static let numberWidth: CGFloat = 48
    static let cellInset: CGFloat = 8
    static let artworkSize: CGFloat = 32
    static let artworkTitleInset: CGFloat = 44
    static let labelHeight: CGFloat = 17
    static let indexFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let playIcon = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))

    static func font(title: Bool = false) -> NSFont {
        .systemFont(ofSize: 13, weight: title ? .medium : .regular)
    }

    static func selection(_ palette: ThemePalette) -> NSColor {
        NSColor(palette.accent).withAlphaComponent(palette.theme == .light ? 0.11 : 0.22)
    }

    static func alternating(_ palette: ThemePalette) -> NSColor {
        (palette.theme == .light ? NSColor.black : .white).withAlphaComponent(0.02)
    }
}

struct LibraryTableSortButton: View {
    let title: LocalizedStringKey
    let selected: Bool
    let descending: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).truncationMode(.tail)
                Image(systemName: selected ? (descending ? "arrow.down" : "arrow.up") : "arrow.up.arrow.down")
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
    }
}

struct LibraryTableResizeHandle: View {
    @Environment(\.themePalette) private var palette
    @State private var startWidth: CGFloat?
    let width: CGFloat
    let minimum: CGFloat
    let resize: (CGFloat) -> Void

    var body: some View {
        Rectangle().fill(palette.separator)
            .frame(width: 1, height: 30)
            .frame(width: 12, height: LibraryTableStyle.headerHeight)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = startWidth ?? width
                    startWidth = start
                    resize(max(minimum, start + value.translation.width))
                }
                .onEnded { _ in startWidth = nil })
            .accessibilityLabel("track_table.resize")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: resize(max(minimum, width + 10))
                case .decrement: resize(max(minimum, width - 10))
                @unknown default: break
                }
            }
    }
}

extension View {
    func libraryTableHeader(_ palette: ThemePalette, showsBackground: Bool = true) -> some View {
        font(.system(size: 10, weight: .semibold))
            .textCase(.uppercase)
            .tracking(1)
            .frame(height: LibraryTableStyle.headerHeight)
            .background(showsBackground ? palette.background : .clear)
            .overlay(alignment: .top) {
                if !showsBackground {
                    Rectangle().fill(palette.separator).frame(height: 1).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(palette.separator).frame(height: 1) }
    }
}

final class LibraryTableLinkButton: NSButton {
    private var normalColor = NSColor.labelColor
    private var hoverColor = NSColor.controlAccentColor
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                      owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func fitTitle(in available: NSRect) {
        let textWidth = (title as NSString).size(withAttributes: [.font: font ?? LibraryTableStyle.font()]).width
        let height: CGFloat = 20
        frame = NSRect(x: available.minX, y: available.midY - height / 2,
                       width: min(available.width, ceil(textWidth)), height: height)
    }

    func setColors(normal: NSColor, hover: NSColor) {
        normalColor = normal
        hoverColor = hover
        updateTitle()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateTitle()
    }

    override func mouseExited(with event: NSEvent) { resetHover() }

    func resetHover() {
        guard hovering else { return }
        hovering = false
        updateTitle()
    }

    private func updateTitle() {
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: hovering ? hoverColor : normalColor,
            .font: font ?? LibraryTableStyle.font(),
        ])
    }
}
