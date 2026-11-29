import AppKit

final class LibraryScrollPosition<ID: Equatable> {
    struct Anchor {
        let id: ID
        let index: Int
        let offset: CGFloat

        func index<Item: Identifiable>(in items: [Item]) -> Int? where Item.ID == ID {
            guard !items.isEmpty else { return nil }
            return items.firstIndex { $0.id == id } ?? min(index, items.count - 1)
        }
    }

    var anchor: Anchor?
}

class VirtualScrollView: NSScrollView {
    private var trackedPosition: ObjectIdentifier?
    private var savePosition: ((VirtualScrollView) -> Void)?
    private var restorePosition: ((VirtualScrollView) -> Bool)?
    private var restoringPosition = false

    func stopTrackingPosition() {
        trackedPosition = nil
        savePosition = nil
        restorePosition = nil
    }

    func trackPosition<Item: Identifiable>(
        _ position: LibraryScrollPosition<Item.ID>,
        items: @escaping () -> [Item],
        firstVisibleIndex: @escaping (CGRect) -> Int?,
        itemFrame: @escaping (Int) -> CGRect?
    ) {
        guard trackedPosition != ObjectIdentifier(position) else { return }
        trackedPosition = ObjectIdentifier(position)
        if let anchor = position.anchor {
            restorePosition = { viewport in
                guard let index = anchor.index(in: items()), let frame = itemFrame(index), !frame.isEmpty else {
                    return false
                }
                let clip = viewport.contentView
                let offset = min(anchor.offset, max(0, frame.height - 1))
                let delta = frame.minY + offset - viewport.documentVisibleRect.minY
                clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: delta)).origin)
                viewport.reflectScrolledClipView(clip)
                return true
            }
            needsLayout = true
        }
        savePosition = { viewport in
            let visible = viewport.documentVisibleRect
            guard let index = firstVisibleIndex(visible), let frame = itemFrame(index) else { return }
            let rows = items()
            guard rows.indices.contains(index) else { return }
            position.anchor = .init(id: rows[index].id, index: index, offset: visible.minY - frame.minY)
        }
    }

    override func layout() {
        super.layout()
        guard let restorePosition, !restoringPosition, window != nil, !contentView.bounds.isEmpty else { return }
        restoringPosition = true
        if restorePosition(self) {
            self.restorePosition = nil
            savePosition?(self)
        }
        restoringPosition = false
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        guard window != nil, !clipView.bounds.isEmpty, restorePosition == nil else { return }
        savePosition?(self)
    }
}
