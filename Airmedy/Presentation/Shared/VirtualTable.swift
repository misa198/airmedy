import AppKit
import SwiftUI

/// Native rows with viewport reuse. The caller supplies reusable cells and owns the header and column layout.
struct VirtualTable<Item: Identifiable & Equatable, Cell: NSView, Configuration: Equatable>: NSViewRepresentable {
    let items: [Item]
    let width: CGFloat
    let rowHeight: CGFloat
    let appearance: NSAppearance?
    let configuration: Configuration
    var scrollsVertically = true
    /// Width of the table currently beyond the parent's right edge.
    var verticalIndicatorTrailingInset: CGFloat = 0
    var scrollBottomPadding: CGFloat = 0
    var itemHeight: ((Item) -> CGFloat)?
    var cellReuseIdentifier: ((Item) -> String)?
    var selectionBackground: NSColor?
    var showsSelectionBackground: ((Item) -> Bool)?
    var alternatingRowBackground: NSColor?
    var alternatesRow: ((Item) -> Bool)?
    var primaryAction: ((Item) -> Void)?
    var showContextMenu: ((Item, [Item], CGPoint) -> Void)?
    /// Opens a menu on a single-selection table and restores its prior selection on dismissal.
    var showTransientContextMenu: ((Item, CGPoint, @escaping () -> Void) -> Void)?
    var activatesOnClick = false
    var selectsOnClick = true
    var currentItemID: Item.ID?
    var revealRequest = 0
    var followsCurrentItem = false
    var scrollPosition: LibraryScrollPosition<Item.ID>?
    var moveBackground: NSColor = .windowBackgroundColor
    var orderRevision = 0
    /// Moves an item between its new neighbors and reports whether the table should expect a new order.
    var move: ((Item, Item?, Item?) async -> Bool)?
    var reorderGrip: KeyPath<Cell, VirtualTableReorderGrip?>?
    @Environment(\.locale) private var locale
    let makeCell: (Item) -> Cell
    let layoutCell: (Cell) -> Void
    let configureCell: (Cell, Item, Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroller = VirtualTableScrollView()
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = scrollsVertically
        scroller.scrollsVertically = scrollsVertically
        scroller.scrollerStyle = .overlay
        scroller.indicatorTrailingInset = verticalIndicatorTrailingInset
        scroller.scrollBottomPadding = scrollBottomPadding

        let coordinator = context.coordinator
        let table = VirtualNativeTable()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.usesAutomaticRowHeights = false
        table.allowsMultipleSelection = showTransientContextMenu == nil && (move == nil || reorderGrip != nil)
        table.allowsEmptySelection = true
        table.rowHeight = rowHeight
        table.appearance = appearance
        let column = NSTableColumn(identifier: Coordinator.cellID)
        column.minWidth = 0
        column.maxWidth = .greatestFiniteMagnitude
        column.width = width
        table.addTableColumn(column)
        table.delegate = coordinator
        table.dataSource = coordinator
        table.target = coordinator
        if activatesOnClick {
            table.action = #selector(Coordinator.activate)
            table.keyboardAction = { [weak coordinator] in coordinator?.activateSelection() }
        } else {
            table.doubleAction = #selector(Coordinator.activate)
        }
        if !selectsOnClick {
            table.activationClickCount = activatesOnClick ? 1 : 2
            table.activateWithoutSelecting = { [weak coordinator] in coordinator?.activateRow($0) }
        }
        table.wantsLayer = move != nil
        table.trackReorder = { [weak coordinator] event, row in
            coordinator?.trackReorder(event, from: row) ?? false
        }
        table.contextAction = { [weak coordinator] row, point in coordinator?.openMenu(for: row, at: point) }
        coordinator.table = table
        scroller.viewportDidLayout = { [weak coordinator] in coordinator?.revealIfNeeded() }
        scroller.documentView = table
        table.reloadData()
        return scroller
    }

    func updateNSView(_ scroller: NSScrollView, context: Context) {
        guard let scroller = scroller as? VirtualTableScrollView,
              let table = scroller.documentView as? NSTableView else { return }
        scroller.indicatorTrailingInset = verticalIndicatorTrailingInset
        let coordinator = context.coordinator
        let previous = coordinator.input
        if scrollPosition == nil, previous.scrollPosition != nil { scroller.stopTrackingPosition() }
        let shouldFollow = followsCurrentItem && previous.currentItemID != currentItemID &&
            previous.currentItemID.map { id in
                let visible = table.rows(in: table.visibleRect)
                return previous.items.indices.dropFirst(min(visible.location, previous.items.count))
                    .prefix(visible.length).contains { previous.items[$0].id == id }
            } == true
        coordinator.input = self
        if move != nil, !table.wantsLayer { table.wantsLayer = true }
        let reorderAvailabilityChanged = (previous.move == nil) != (move == nil)
        if reorderAvailabilityChanged || previous.orderRevision != orderRevision || previous.rowHeight != rowHeight {
            coordinator.cancelReorder()
        }
        if table.appearance != appearance { table.appearance = appearance }
        if table.rowHeight != rowHeight { table.rowHeight = rowHeight }
        if table.tableColumns[0].width != width { table.tableColumns[0].width = width }

        let dataChanged = previous.items != items
        if dataChanged && (previous.items.count != items.count ||
            !zip(previous.items, items).allSatisfy({ $0.id == $1.id })) {
            coordinator.cancelReorder()
            let selected = Set(table.selectedRowIndexes.compactMap {
                previous.items.indices.contains($0) ? previous.items[$0].id : nil
            })
            table.reloadData()
            if !selected.isEmpty {
                table.selectRowIndexes(IndexSet(items.indices.filter { selected.contains(items[$0].id) }),
                                       byExtendingSelection: false)
            }
        }
        if itemHeight != nil, previous.rowHeight != rowHeight {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: items.indices))
        }
        if previous.scrollBottomPadding != scrollBottomPadding {
            scroller.scrollBottomPadding = scrollBottomPadding
            scroller.tile()
        }
        if !previous.followsCurrentItem, let previousID = previous.currentItemID, previousID != currentItemID {
            coordinator.clearSelection(for: previousID)
        }

        let needsConfiguration = dataChanged || previous.configuration != configuration ||
            previous.rowHeight != rowHeight || reorderAvailabilityChanged
        table.enumerateAvailableRowViews { rowView, index in
            coordinator.applyRowStyle(to: rowView, at: index)
            guard items.indices.contains(index),
                  let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? Cell else { return }
            layoutCell(cell)
            if needsConfiguration { coordinator.configure(cell, at: index) }
        }
        coordinator.revealIfNeeded()
        if shouldFollow, let currentItemID, let row = items.firstIndex(where: { $0.id == currentItemID }) {
            table.scrollRowToVisible(row)
        }
        if let scrollPosition {
            scroller.trackPosition(scrollPosition, items: { [weak coordinator] in coordinator?.input.items ?? [] },
                                   firstVisibleIndex: { [weak table] visible in
                                       guard let table else { return nil }
                                       let rows = table.rows(in: visible)
                                       return rows.length > 0 ? rows.location : nil
                                   }, itemFrame: { [weak table] row in
                                       guard let table, row < table.numberOfRows else { return nil }
                                       return table.rect(ofRow: row)
                                   })
        }
    }

    static func dismantleNSView(_ scroller: NSScrollView, coordinator: Coordinator) {
        (scroller as? VirtualScrollView)?.stopTrackingPosition()
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        static var cellID: NSUserInterfaceItemIdentifier { .init("virtual-table-row") }
        var input: VirtualTable
        weak var table: NSTableView?
        private var revealedRequest: Int?
        private var drag: (source: Int, destination: Int)?
        private var pendingDrop: NSImageView?
        private var committingMove = false
        private var transientMenuID: Item.ID?

        init(_ input: VirtualTable) { self.input = input }

        func numberOfRows(in tableView: NSTableView) -> Int { input.items.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let item = input.items[row]
            let identifier = input.cellReuseIdentifier.map { NSUserInterfaceItemIdentifier($0(item)) } ?? Self.cellID
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? Cell ?? input.makeCell(item)
            cell.identifier = identifier
            input.layoutCell(cell)
            configure(cell, at: row)
            return cell
        }

        override func responds(to selector: Selector!) -> Bool {
            if selector == #selector(NSTableViewDelegate.tableView(_:heightOfRow:)) {
                return input.itemHeight != nil
            }
            return super.responds(to: selector)
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard let height = input.itemHeight, input.items.indices.contains(row) else { return input.rowHeight }
            return height(input.items[row])
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            guard input.selectionBackground != nil else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("virtual-table-selection")
            let rowView = tableView.makeView(withIdentifier: identifier, owner: nil) as? VirtualTableSelectionRow
                ?? VirtualTableSelectionRow()
            rowView.identifier = identifier
            return rowView
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            applyRowStyle(to: rowView, at: row)
            if tableView.wantsLayer { positionRow(rowView, at: row, animated: false) }
        }

        func applyRowStyle(to rowView: NSTableRowView, at row: Int) {
            guard input.items.indices.contains(row) else { return }
            let alternates = input.alternatesRow?(input.items[row]) ?? row.isMultiple(of: 2)
            let background = alternates ? input.alternatingRowBackground ?? .clear : .clear
            if rowView.backgroundColor != background { rowView.backgroundColor = background }
            if let selectionRow = rowView as? VirtualTableSelectionRow {
                let showsBackground = input.showsSelectionBackground?(input.items[row]) ?? true
                let fill = showsBackground ? input.selectionBackground : nil
                if selectionRow.fill != fill {
                    selectionRow.fill = fill
                    selectionRow.needsDisplay = true
                }
            }
        }

        func configure(_ cell: Cell, at row: Int) {
            let item = input.items[row]
            input.configureCell(cell, item, row)
            guard let key = input.reorderGrip, let grip = cell[keyPath: key] else { return }
            grip.setAccessibilityCustomActions(input.move == nil ? [] : [-1, 1].compactMap { step in
                guard input.items.indices.contains(row + step) else { return nil }
                let name = step < 0
                    ? String(localized: "sidebar.move_playlist_up", locale: input.locale)
                    : String(localized: "sidebar.move_playlist_down", locale: input.locale)
                return NSAccessibilityCustomAction(name: name) { [weak self, weak cell] in
                    guard let self, let cell, let table = self.table, self.drag == nil else { return false }
                    let source = table.row(for: cell)
                    guard self.input.items.indices.contains(source), self.input.items[source].id == item.id else { return false }
                    return self.commitMove(from: source, to: source + step)
                }
            })
        }

        @objc func activate() {
            if let row = table?.clickedRow { activateRow(row) }
        }

        func activateRow(_ row: Int) {
            guard input.items.indices.contains(row) else { return }
            if input.activatesOnClick { table?.deselectAll(nil) }
            input.primaryAction?(input.items[row])
        }

        func activateSelection() {
            guard pendingDrop == nil, let row = table?.selectedRow, input.items.indices.contains(row) else { return }
            input.primaryAction?(input.items[row])
        }

        func revealIfNeeded() {
            guard revealedRequest != input.revealRequest, let id = input.currentItemID,
                  let table, let scrollView = table.enclosingScrollView,
                  scrollView.contentView.bounds.height > 0, scrollView.contentView.bounds.width > 0,
                  let row = input.items.firstIndex(where: { $0.id == id }),
                  row < table.numberOfRows else { return }
            revealedRequest = input.revealRequest
            let clip = scrollView.contentView
            let origin = NSPoint(x: clip.bounds.minX, y: table.rect(ofRow: row).minY)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            scrollView.reflectScrolledClipView(clip)
        }

        func trackReorder(_ event: NSEvent, from source: Int) -> Bool {
            guard let table, let window = table.window, let scrollView = table.enclosingScrollView,
                  input.move != nil, input.items.indices.contains(source) else { return false }
            if let key = input.reorderGrip {
                guard let cell = table.view(atColumn: 0, row: source, makeIfNecessary: false) as? Cell,
                      let grip = cell[keyPath: key], !grip.isHidden,
                      grip.bounds.contains(grip.convert(event.locationInWindow, from: nil)) else { return false }
            }
            guard pendingDrop == nil, !committingMove else { return true }
            window.makeFirstResponder(table)
            let clip = scrollView.contentView
            let start = table.convert(event.locationInWindow, from: nil)
            let frame = table.rect(ofRow: source)
            let grabOffset = start.y - frame.minY
            var point = event.locationInWindow
            var preview: NSImageView?
            var movedPointer = false
            var released = false
            var nextScroll = Date.distantPast
            drag = (source, source)
            defer {
                if pendingDrop == nil {
                    preview?.removeFromSuperview()
                    cancelReorder()
                }
            }

            while drag != nil, table.window === window, window.isVisible {
                let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                                            until: Date(timeIntervalSinceNow: 1.0 / 60),
                                            inMode: .eventTracking, dequeue: true)
                if let next {
                    if next.type == .keyDown {
                        if next.keyCode == 53 { break }
                        continue
                    }
                    point = next.locationInWindow
                    released = next.type == .leftMouseUp
                }
                guard drag != nil else { break }
                let local = table.convert(point, from: nil)
                let movedVertically = abs(local.y - start.y) >= 4
                if next?.type == .leftMouseDragged {
                    movedPointer = movedPointer || movedVertically || abs(local.x - start.x) >= 4
                    if preview == nil, movedVertically {
                        guard let row = table.rowView(atRow: source, makeIfNecessary: false),
                              let bitmap = row.bitmapImageRepForCachingDisplay(in: row.bounds) else { break }
                        row.cacheDisplay(in: row.bounds, to: bitmap)
                        let image = NSImage(size: row.bounds.size)
                        image.addRepresentation(bitmap)
                        let view = NSImageView(frame: frame)
                        view.image = image
                        view.setAccessibilityElement(false)
                        view.wantsLayer = true
                        view.layer?.backgroundColor = input.moveBackground.cgColor
                        view.layer?.zPosition = 1
                        table.addSubview(view, positioned: .above, relativeTo: nil)
                        preview = view
                        positionRow(row, at: source, animated: false)
                    }
                }
                if let preview {
                    if !released, Date() >= nextScroll {
                        nextScroll = Date(timeIntervalSinceNow: 1.0 / 60)
                        let viewport = table.visibleRect
                        let edge = min(24, viewport.height / 3)
                        let step = max(-14, min(0, local.y - viewport.minY - edge))
                            + min(14, max(0, local.y - viewport.maxY + edge))
                        if step != 0 {
                            let bounds = clip.bounds.offsetBy(dx: 0, dy: step)
                            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                            scrollView.reflectScrolledClipView(clip)
                        }
                    }
                    let viewport = table.visibleRect
                    let pointerY = table.convert(point, from: nil).y
                    let top = min(max(viewport.minY, pointerY - grabOffset), max(viewport.minY, viewport.maxY - frame.height))
                    preview.setFrameOrigin(NSPoint(x: frame.minX, y: top))
                    let target = min(max(viewport.minY, pointerY), viewport.maxY) - grabOffset
                    let offset = Int(((target - frame.minY) / frame.height).rounded())
                    let destination = min(max(0, source + offset), input.items.count - 1)
                    if drag?.destination != destination {
                        drag = (source, destination)
                        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        table.enumerateAvailableRowViews { rowView, row in
                            self.positionRow(rowView, at: row, animated: animated)
                        }
                    }
                }
                if released { break }
            }

            guard released, let drag else { return true }
            if preview == nil {
                if input.activatesOnClick, !movedPointer, table.visibleRect.contains(table.convert(point, from: nil)),
                   table.row(at: table.convert(point, from: nil)) == source {
                    table.deselectAll(nil)
                    input.primaryAction?(input.items[source])
                }
            } else if let preview, drag.destination != source {
                preview.setFrameOrigin(table.rect(ofRow: drag.destination).origin)
                pendingDrop = preview
                if !commitMove(from: source, to: drag.destination) { cancelReorder() }
            }
            return true
        }

        private func commitMove(from source: Int, to destination: Int) -> Bool {
            let items = input.items
            guard !committingMove, let move = input.move,
                  items.indices.contains(source), items.indices.contains(destination),
                  source != destination else { return false }
            let preceding = destination > source ? destination : destination - 1
            let following = destination > source ? destination + 1 : destination
            let item = items[source]
            let previous = items.indices.contains(preceding) ? items[preceding] : nil
            let next = items.indices.contains(following) ? items[following] : nil
            committingMove = true
            // Keep the settled rows visible until the new order reaches the table.
            Task { [weak self, weak preview = pendingDrop] in
                let changed = await move(item, previous, next)
                guard let self else { return }
                self.committingMove = false
                if !changed, let preview, self.pendingDrop === preview { self.cancelReorder() }
            }
            return true
        }

        func cancelReorder() {
            guard drag != nil else { return }
            drag = nil
            pendingDrop?.removeFromSuperview()
            pendingDrop = nil
            table?.enumerateAvailableRowViews { rowView, row in
                self.positionRow(rowView, at: row, animated: false)
            }
        }

        private func positionRow(_ rowView: NSTableRowView, at row: Int, animated: Bool) {
            rowView.alphaValue = row == drag?.source ? 0 : 1
            rowView.wantsLayer = true
            guard let layer = rowView.layer else { return }
            var offset: CGFloat = 0
            if let drag {
                if row > drag.source, row <= drag.destination { offset = -input.rowHeight }
                if row < drag.source, row >= drag.destination { offset = input.rowHeight }
            }
            // Translate the layer so AppKit's row geometry and reuse stay intact.
            let parent = rowView.superview
            let layerOffset = parent.map {
                $0.convertToLayer(NSPoint(x: 0, y: offset)).y - $0.convertToLayer(.zero).y
            } ?? offset
            let transform = CATransform3DMakeTranslation(0, layerOffset, 0)
            let key = "reorder"
            if animated, !CATransform3DEqualToTransform(layer.transform, transform) {
                let slide = CABasicAnimation(keyPath: "transform")
                slide.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
                slide.toValue = NSValue(caTransform3D: transform)
                slide.duration = 0.16
                slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(slide, forKey: key)
            } else if !animated {
                layer.removeAnimation(forKey: key)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = transform
            CATransaction.commit()
        }

        func openMenu(for index: Int, at point: CGPoint) {
            let showMenu = input.showContextMenu
            let showTransientMenu = input.showTransientContextMenu
            guard pendingDrop == nil, input.items.indices.contains(index), let table,
                  showMenu != nil || showTransientMenu != nil else { return }
            let previousRow = table.selectedRow
            let previousID = input.items.indices.contains(previousRow) ? input.items[previousRow].id : nil
            if !table.selectedRowIndexes.contains(index) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            let selected = table.selectedRowIndexes.compactMap {
                input.items.indices.contains($0) ? input.items[$0] : nil
            }
            let clicked = input.items[index]
            let currentID = input.currentItemID
            // Let the originating click finish before the menu panel takes key focus.
            DispatchQueue.main.async { [weak self, weak table, weak window = table.window] in
                guard let table, let window, table.window === window else { return }
                if let showTransientMenu {
                    self?.transientMenuID = clicked.id
                    showTransientMenu(clicked, point) { [weak self] in
                        guard let self else { return }
                        if self.transientMenuID == clicked.id { self.transientMenuID = nil }
                        let changedCurrent = previousID == currentID && currentID != self.input.currentItemID
                        self.restoreSelection(changedCurrent ? nil : previousID, replacing: clicked.id)
                    }
                } else {
                    showMenu?(clicked, selected, point)
                }
            }
        }

        func clearSelection(for id: Item.ID) {
            guard id != transientMenuID, let table, input.items.indices.contains(table.selectedRow),
                  input.items[table.selectedRow].id == id else { return }
            table.deselectRow(table.selectedRow)
        }

        private func restoreSelection(_ previousID: Item.ID?, replacing clickedID: Item.ID) {
            guard let table, input.items.indices.contains(table.selectedRow),
                  input.items[table.selectedRow].id == clickedID, previousID != clickedID else { return }
            if let previousID, let row = input.items.firstIndex(where: { $0.id == previousID }) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                table.deselectRow(table.selectedRow)
            }
        }
    }
}

private final class VirtualTableSelectionRow: NSTableRowView {
    var fill: NSColor?

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawBackground(in dirtyRect: NSRect) {
        if !isSelected || fill == nil { super.drawBackground(in: dirtyRect) }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard let fill else { return }
        fill.setFill()
        dirtyRect.intersection(bounds).fill()
    }
}

final class VirtualTableReorderGrip: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func resetCursorRects() {
        if !isHidden { addCursorRect(bounds, cursor: .openHand) }
    }
}

private final class VirtualNativeTable: NSTableView {
    var contextAction: ((Int, CGPoint) -> Void)?
    var activateWithoutSelecting: ((Int) -> Void)?
    var activationClickCount = 2
    var keyboardAction: (() -> Void)?
    var trackReorder: ((NSEvent, Int) -> Bool)?

    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if !event.modifierFlags.contains(.control) {
            if index >= 0, trackReorder?(event, index) == true { return }
            if let activateWithoutSelecting {
                window?.makeFirstResponder(self)
                if event.clickCount == activationClickCount { activateWithoutSelecting(index) }
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if let keyboardAction, event.characters == "\r" || event.characters == "\u{3}" {
            keyboardAction()
        } else {
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let location = event.locationInWindow
        let point = event.window?.convertPoint(toScreen: location) ?? location
        let local = convert(window?.convertPoint(fromScreen: point) ?? location, from: nil)
        contextAction?(row(at: local), point)
        return nil
    }

    override func accessibilityPerformShowMenu() -> Bool {
        let index = selectedRow
        guard index >= 0, let window, let contextAction else { return false }
        let visibleRow = rect(ofRow: index).intersection(visibleRect)
        guard !visibleRow.isEmpty else { return false }
        let center = NSPoint(x: visibleRow.midX, y: visibleRow.midY)
        contextAction(index, window.convertPoint(toScreen: convert(center, to: nil)))
        return true
    }
}

private final class VirtualTableScrollView: VirtualScrollView {
    var viewportDidLayout: (() -> Void)?
    var scrollBottomPadding: CGFloat = 0
    var scrollsVertically = true

    override func layout() {
        super.layout()
        viewportDidLayout?()
    }

    var indicatorTrailingInset: CGFloat = 0 {
        didSet {
            if oldValue != indicatorTrailingInset { positionVerticalScroller() }
        }
    }

    override func tile() {
        super.tile()
        // AppKit can add the initial clip-view height to an already sized table.
        if let table = documentView as? NSTableView {
            let rowsBottom = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
            let height = max(rowsBottom + scrollBottomPadding, contentView.bounds.height)
            if table.frame.height != height {
                table.setFrameSize(NSSize(width: table.frame.width, height: height))
            }
        }
        positionVerticalScroller()
    }

    private func positionVerticalScroller() {
        guard let verticalScroller else { return }
        let frame = verticalScroller.frame
        let x = max(bounds.minX, bounds.maxX - indicatorTrailingInset - frame.width)
        if frame.minX != x { verticalScroller.setFrameOrigin(NSPoint(x: x, y: frame.minY)) }
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), let enclosingScrollView {
            enclosingScrollView.scrollWheel(with: event)
        } else if !scrollsVertically {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
