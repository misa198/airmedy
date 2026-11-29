import AppKit
import SwiftUI

/// A vertically scrolling adaptive grid of reusable AppKit items.
struct VirtualGrid<Item: Identifiable & Equatable, Cell: NSCollectionViewItem, Configuration: Equatable>: View {
    let items: [Item]
    let minimumWidth: CGFloat
    let horizontalGap: CGFloat
    let verticalGap: CGFloat
    let inset: CGFloat
    let itemHeight: (CGFloat) -> CGFloat
    let configuration: Configuration
    var scrollPosition: LibraryScrollPosition<Item.ID>?
    var endDisplay: ((Cell) -> Void)? = nil
    let configureCell: (Cell, Item) -> Void

    var body: some View {
        GeometryReader { geometry in
            Viewport(input: self, width: geometry.size.width)
                .animation(nil, value: geometry.size.width)
        }
    }

    private struct Viewport: NSViewRepresentable {
        let input: VirtualGrid
        let width: CGFloat

        func makeCoordinator() -> Coordinator { Coordinator(input) }

        func makeNSView(context: Context) -> NSScrollView {
            let flow = NSCollectionViewFlowLayout()
            let collection = CollectionView()
            collection.collectionViewLayout = flow
            collection.backgroundColors = [.clear]
            collection.register(Cell.self, forItemWithIdentifier: Coordinator.cellID)
            collection.dataSource = context.coordinator
            collection.delegate = context.coordinator
            applyLayout(to: collection, flow: flow)
            let scroller = VirtualScrollView()
            scroller.drawsBackground = false
            scroller.hasVerticalScroller = true
            scroller.scrollerStyle = .overlay
            scroller.documentView = collection
            collection.reloadData()
            return scroller
        }

        func updateNSView(_ scroller: NSScrollView, context: Context) {
            guard let scroller = scroller as? VirtualScrollView,
                  let collection = scroller.documentView as? CollectionView,
                  let flow = collection.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
            let coordinator = context.coordinator
            let previous = coordinator.input
            if input.scrollPosition == nil, previous.scrollPosition != nil { scroller.stopTrackingPosition() }
            coordinator.input = input
            applyLayout(to: collection, flow: flow)
            if previous.items.count != input.items.count {
                collection.reloadData()
            } else if previous.items != input.items || previous.configuration != input.configuration {
                for cell in collection.visibleItems() {
                    guard let cell = cell as? Cell, let index = collection.indexPath(for: cell)?.item,
                          input.items.indices.contains(index) else { continue }
                    input.configureCell(cell, input.items[index])
                }
            }
            if let position = input.scrollPosition {
                scroller.trackPosition(position, items: { [weak coordinator] in coordinator?.input.items ?? [] },
                                       firstVisibleIndex: { [weak flow] visible in
                                           flow?.layoutAttributesForElements(in: visible)
                                               .compactMap { $0.indexPath?.item }.min()
                                       }, itemFrame: { [weak collection] index in
                                           collection?.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
                                       })
            }
        }

        static func dismantleNSView(_ scroller: NSScrollView, coordinator: Coordinator) {
            (scroller as? VirtualScrollView)?.stopTrackingPosition()
            guard let collection = scroller.documentView as? CollectionView else { return }
            collection.delegate = nil
            collection.dataSource = nil
            for case let cell as Cell in collection.visibleItems() {
                coordinator.input.endDisplay?(cell)
            }
        }

        private func applyLayout(to collection: CollectionView, flow: NSCollectionViewFlowLayout) {
            collection.layoutWidth = width
            let horizontalGap = input.horizontalGap
            let verticalGap = input.verticalGap
            let inset = input.inset
            let minimumWidth = input.minimumWidth
            let itemHeight = input.itemHeight
            let insets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
            if flow.minimumInteritemSpacing != horizontalGap { flow.minimumInteritemSpacing = horizontalGap }
            if flow.minimumLineSpacing != verticalGap { flow.minimumLineSpacing = verticalGap }
            if !NSEdgeInsetsEqual(flow.sectionInset, insets) { flow.sectionInset = insets }
            collection.sizeForWidth = { [minimumWidth, horizontalGap, inset, itemHeight] viewportWidth in
                let width = Self.columnWidth(viewport: viewportWidth, minimum: minimumWidth,
                                             gap: horizontalGap, inset: inset)
                return NSSize(width: width, height: itemHeight(width))
            }
        }

        static func columnWidth(viewport: CGFloat, minimum: CGFloat, gap: CGFloat, inset: CGFloat) -> CGFloat {
            let width = max(1, viewport - 2 * inset)
            let columns = max(1, floor((width + gap) / (minimum + gap)))
            return max(1, floor((width - (columns - 1) * gap) / columns))
        }

        private final class CollectionView: NSCollectionView {
            var layoutWidth: CGFloat? {
                didSet {
                    setFrameSize(NSSize(width: layoutWidth ?? frame.width, height: frame.height))
                    updateItemSize()
                }
            }
            var sizeForWidth: ((CGFloat) -> NSSize)? {
                didSet { updateItemSize() }
            }

            override func setFrameSize(_ newSize: NSSize) {
                let size = NSSize(width: layoutWidth ?? newSize.width, height: newSize.height)
                let widthChanged = frame.width != size.width
                super.setFrameSize(size)
                if widthChanged { updateItemSize() }
            }

            private func updateItemSize() {
                // Card sizes follow SwiftUI's destination width, not the animated native clip width.
                guard let flow = collectionViewLayout as? NSCollectionViewFlowLayout,
                      let size = sizeForWidth?(bounds.width), flow.itemSize != size else { return }
                flow.itemSize = size
            }
        }

        final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
            static var cellID: NSUserInterfaceItemIdentifier { .init("virtual-grid-item") }
            var input: VirtualGrid

            init(_ input: VirtualGrid) { self.input = input }

            func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
                input.items.count
            }

            func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
                let item = collectionView.makeItem(withIdentifier: Self.cellID, for: path)
                if let item = item as? Cell, input.items.indices.contains(path.item) {
                    input.configureCell(item, input.items[path.item])
                }
                return item
            }

            func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                                forRepresentedObjectAt indexPath: IndexPath) {
                if let cell = item as? Cell { input.endDisplay?(cell) }
            }
        }
    }
}
