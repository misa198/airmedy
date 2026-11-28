import AppKit
import SwiftUI
import XCTest
@testable import Airmedy

final class TrackTableTests: XCTestCase {
    @MainActor
    func testAlbumContextMenuDismissalClearsRowHighlight() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let menu = LiquidGlassContextMenuPresenter()
        defer { menu.closeImmediately() }
        let opened = expectation(description: "Album context menu opened")
        let host = NSHostingView(rootView:
            VirtualTable(items: [Album(id: "album")], width: 320, rowHeight: 64,
                         appearance: nil, configuration: false,
                         showTransientContextMenu: { _, point, onDismiss in
                             menu.present(at: point, reduceMotion: true, onDismiss: onDismiss) {
                                 Text("Album actions")
                             }
                             opened.fulfill()
                         }, activatesOnClick: true, selectsOnClick: false,
                         makeCell: { _ in NSView() }, layoutCell: { _ in }) { _, _, _ in }
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))
        let row = table.rect(ofRow: 0)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        _ = table.menu(for: event)
        await fulfillment(of: [opened], timeout: 2)
        XCTAssertEqual(table.selectedRow, 0)
        menu.close()
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
    }

    @MainActor
    func testSingleClickOpensAlbumWithoutSelectingRow() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let album = Album(id: "album")
        var openedID: String?
        let host = NSHostingView(rootView:
            VirtualTable(items: [album], width: 320, rowHeight: 64, appearance: nil, configuration: false,
                         primaryAction: { openedID = $0.id }, activatesOnClick: true, selectsOnClick: false,
                         makeCell: { _ in NSView() }, layoutCell: { _ in }) { _, _, _ in }
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))
        let row = table.rect(ofRow: 0)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        let observer = NotificationCenter.default.addObserver(forName: NSTableView.selectionDidChangeNotification,
                                                              object: table, queue: .main) { notification in
            MainActor.assumeIsolated {
                XCTAssertEqual((notification.object as? NSTableView)?.selectedRow, -1,
                               "Click must never briefly select the album row")
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        table.mouseDown(with: event)
        XCTAssertEqual(openedID, album.id)
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
    }

    @MainActor
    func testGridDrawerLayoutReceivesOnlyTheDestinationWidth() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let state = DrawerResizeTestState()
        let host = NSHostingView(rootView: DrawerResizeTestView(state: state, interpolatesLayout: false))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()

        for inset: CGFloat in [320, 0] {
            var widths: [CGFloat] = []
            state.didLayout = { widths.append($0) }
            withAnimation(.easeInOut(duration: 0.3)) { state.inset = inset }
            try await Task.sleep(for: .milliseconds(450))
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(widths.contains { abs($0 - (950 - inset)) < 0.01 })
            XCTAssertFalse(widths.contains { $0 > 631 && $0 < 949 }, "Unexpected intermediate layouts: \(widths)")
        }
        state.didLayout = nil
    }

    @MainActor
    func testDrawerResizeDeliversIntermediateWidthsToNativeTable() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let state = DrawerResizeTestState()
        let host = NSHostingView(rootView: DrawerResizeTestView(state: state))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))

        for inset: CGFloat in [320, 0] {
            let intermediate = expectation(description: "Table receives an intermediate width")
            let settled = expectation(description: "Table reaches the target width")
            var sawIntermediate = false
            var sawTarget = false
            state.didLayout = { width in
                if !sawIntermediate, width > 631, width < 949 {
                    sawIntermediate = true
                    intermediate.fulfill()
                }
                if !sawTarget, abs(width - (950 - inset)) < 0.01 {
                    sawTarget = true
                    settled.fulfill()
                }
            }
            withAnimation(.easeInOut(duration: 0.3)) { state.inset = inset }
            await fulfillment(of: [intermediate, settled], timeout: 3)
            XCTAssertTrue(findTable(in: host) === table)
            XCTAssertEqual(table.tableColumns[0].width, 950 - inset, accuracy: 0.01)
        }
        state.didLayout = nil
    }

    @MainActor
    func testQueueClearsSelectionFromOutgoingTrackWhenPlaybackAdvances() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let tracks = ["a", "b", "c"].map { Track(id: $0) }
        let menuOpened = expectation(description: "Queue context menu opened")
        var dismiss: (() -> Void)?

        func queue(currentID: String) -> some View {
            VirtualTable(items: tracks, width: 320, rowHeight: 64, appearance: nil, configuration: currentID,
                         showTransientContextMenu: { _, _, onDismiss in
                             dismiss = onDismiss
                             menuOpened.fulfill()
                         },
                         currentItemID: currentID,
                         makeCell: { _ in NSView() }, layoutCell: { _ in }) { _, _, _ in }
        }

        let host = NSHostingView(rootView: queue(currentID: "a"))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))
        XCTAssertFalse(table.allowsMultipleSelection)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

        host.rootView = queue(currentID: "b")
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(findTable(in: host) === table)
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)

        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let row = table.rect(ofRow: 1)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        _ = table.menu(for: event)
        await fulfillment(of: [menuOpened], timeout: 2)
        host.rootView = queue(currentID: "c")
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 1))
        try XCTUnwrap(dismiss)()
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
    }

    @MainActor
    func testFullscreenQueueClickDoesNotSelectAndDoubleClickStillPlays() async throws {
        let window = TableDragTestWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 180),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let tracks = [Track(id: "a"), Track(id: "b")]
        let menuOpened = expectation(description: "Queue context menu opens")
        var played: [String] = []
        var dismiss: (() -> Void)?
        let host = NSHostingView(rootView: TrackTableViewport(
            tracks: tracks, columns: [.title], widths: [.title: 192], width: 240, viewport: 240, offset: 0,
            rowHeight: 56, compact: true, library: nil, currentID: nil, playing: false, favoritePending: [],
            palette: ThemePalette(theme: .dark), locale: Locale(identifier: "en"),
            play: { played.append($0) }, toggleFavorite: { _ in }, open: { _ in },
            showTransientContextMenu: { _, _, onDismiss in
                dismiss = onDismiss
                menuOpened.fulfill()
            }
        ))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))
        let row = table.rect(ofRow: 1)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)

        func event(_ type: NSEvent.EventType, count: Int = 1) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 0, clickCount: count, pressure: 1))
        }

        window.dragEvents = [try event(.leftMouseUp)]
        table.mouseDown(with: try event(.leftMouseDown))
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
        XCTAssertTrue(played.isEmpty)
        window.dragEvents = [try event(.leftMouseUp, count: 2)]
        table.mouseDown(with: try event(.leftMouseDown, count: 2))
        XCTAssertEqual(played, ["b"])
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)

        _ = table.menu(for: try event(.rightMouseDown))
        await fulfillment(of: [menuOpened], timeout: 2)
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 1))
        try XCTUnwrap(dismiss)()
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
    }

    @MainActor
    func testQueueFollowsPlaybackOnlyWhenOutgoingTrackIsVisible() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let tracks = (0..<40).map { Track(id: String($0)) }

        func queue(current: Int) -> some View {
            VirtualTable(items: tracks, width: 320, rowHeight: 48, appearance: nil, configuration: current,
                         currentItemID: tracks[current].id, followsCurrentItem: true,
                         makeCell: { _ in NSView() }, layoutCell: { _ in }) { _, _, _ in }
        }

        let host = NSHostingView(rootView: queue(current: 0))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))
        XCTAssertTrue(table.visibleRect.intersects(table.rect(ofRow: 0)))

        host.rootView = queue(current: 20)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(table.visibleRect.intersects(table.rect(ofRow: 20)))

        table.scrollRowToVisible(0)
        let origin = table.visibleRect.origin
        XCTAssertFalse(table.visibleRect.intersects(table.rect(ofRow: 20)))
        host.rootView = queue(current: 30)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.visibleRect.origin, origin)
    }

    @MainActor
    func testQueueDropKeepsNewPositionWhileMoveIsPending() async throws {
        let window = TableDragTestWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let a = Track(id: "a"), b = Track(id: "b"), c = Track(id: "c")
        let moveStarted = expectation(description: "Queue move started")
        var finishMove: CheckedContinuation<Bool, Never>?

        func queue(_ items: [Track]) -> some View {
            VirtualTable(items: items, width: 320, rowHeight: 64, appearance: nil, configuration: false,
                         move: { item, previous, target in
                             XCTAssertEqual(item.id, a.id)
                             XCTAssertEqual(previous?.id, b.id)
                             XCTAssertEqual(target?.id, c.id)
                             return await withCheckedContinuation { continuation in
                                 finishMove = continuation
                                 moveStarted.fulfill()
                             }
                         }, makeCell: { _ in NSTextField(labelWithString: "") }, layoutCell: { _ in }) { cell, track, _ in
                cell.stringValue = track.id
            }
        }

        let host = NSHostingView(rootView: queue([a, b, c]))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))

        func event(_ type: NSEvent.EventType, row: Int, offset: CGFloat = 0) throws -> NSEvent {
            let frame = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: frame.midX, y: frame.midY + offset), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        }

        window.dragEvents = [try event(.leftMouseDragged, row: 1, offset: -8),
                             try event(.leftMouseUp, row: 1, offset: -8)]
        table.mouseDown(with: try event(.leftMouseDown, row: 0))
        await fulfillment(of: [moveStarted], timeout: 2)
        defer { finishMove?.resume(returning: true) }

        let preview = try XCTUnwrap(table.subviews.first { $0 is NSImageView })
        XCTAssertEqual(preview.frame.minY, table.rect(ofRow: 1).minY)
        XCTAssertEqual(table.rowView(atRow: 0, makeIfNecessary: false)?.alphaValue, 0)

        host.rootView = queue([b, a, c])
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(preview.superview)
        XCTAssertEqual((table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSTextField)?.stringValue, a.id)
        XCTAssertEqual(table.rowView(atRow: 1, makeIfNecessary: true)?.alphaValue, 1)
    }

    @MainActor
    func testPlaylistGripLocksHorizontallyAndRestoresRowsAfterFailedDrop() async throws {
        let window = TableDragTestWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let tracks = ["a", "b", "c"].map { Track(id: $0, title: $0) }
        var moves: [String] = []
        var finishMove: CheckedContinuation<Bool, Never>?
        let moveStarted = expectation(description: "Playlist move started")
        func move(_ item: Track, _ previous: Track?, _ next: Track?) async -> Bool {
            moves = [item.id, previous?.id ?? "", next?.id ?? ""]
            return await withCheckedContinuation {
                finishMove = $0
                moveStarted.fulfill()
            }
        }
        func viewport(reorder: Bool) -> TrackTableViewport {
            var viewport = TrackTableViewport(
                tracks: tracks, columns: [.title], widths: [.number: 48, .title: 244],
                width: 320, viewport: 320, offset: 0, rowHeight: 56, compact: true,
                library: nil, currentID: nil, playing: false, favoritePending: [],
                palette: ThemePalette(theme: .light), locale: Locale(identifier: "en"),
                play: { _ in XCTFail("The grip must never start playback") },
                toggleFavorite: { _ in }, open: { _ in }, gripWidth: reorder ? 28 : 0
            )
            if reorder { viewport.move = { await move($0, $1, $2) } }
            return viewport
        }

        let host = NSHostingView(rootView: viewport(reorder: true))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))
        let row = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TrackNativeRow)
        let grip = try XCTUnwrap(row.reorderGrip)
        XCTAssertNotNil(grip.image)
        XCTAssertEqual(grip.accessibilityCustomActions()?.count, 1)
        XCTAssertTrue(table.allowsMultipleSelection)

        func event(_ type: NSEvent.EventType, x: CGFloat, row: Int) throws -> NSEvent {
            let point = table.convert(NSPoint(x: x, y: table.rect(ofRow: row).midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let press = try event(.leftMouseDown, x: grip.frame.midX, row: 0)
        window.dragEvents = [try event(.leftMouseDragged, x: 240, row: 0),
                             try event(.leftMouseUp, x: 240, row: 0)]
        table.mouseDown(with: press)
        XCTAssertTrue(moves.isEmpty)
        XCTAssertFalse(table.subviews.contains { $0 is NSImageView })

        window.dragEvents = [try event(.leftMouseDragged, x: 240, row: 1),
                             try event(.leftMouseUp, x: 240, row: 1)]
        table.mouseDown(with: press)
        await fulfillment(of: [moveStarted], timeout: 2)
        defer { finishMove?.resume(returning: false) }
        XCTAssertEqual(moves, ["a", "b", "c"])
        let preview = try XCTUnwrap(table.subviews.first { $0 is NSImageView })
        XCTAssertEqual(preview.frame.origin, table.rect(ofRow: 1).origin)
        XCTAssertEqual(table.rowView(atRow: 0, makeIfNecessary: false)?.alphaValue, 0)

        finishMove?.resume(returning: false)
        finishMove = nil
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "superview == nil"),
                                                         object: preview)], timeout: 2)
        XCTAssertEqual(table.rowView(atRow: 0, makeIfNecessary: false)?.alphaValue, 1)

        host.rootView = viewport(reorder: false)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(grip.isHidden)
    }

    @MainActor
    func testGroupedVirtualTableKeepsMixedHeightsAndLoadsOnlyVisibleCells() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let items = [GroupedAlbumTracks.Row.album(Album(id: "a"), group: 0)] +
            (0..<2_000).map { GroupedAlbumTracks.Row.track(Track(id: String($0)), group: 0, index: $0) }
        var configured = 0
        func list(height: CGFloat) -> some View {
            VirtualTable(items: items, width: 560, rowHeight: height, appearance: nil, configuration: false,
                         itemHeight: { $0.isAlbum ? 168 : height },
                         cellReuseIdentifier: { $0.isAlbum ? "album" : "track" },
                         makeCell: { _ in NSTableCellView() }, layoutCell: { _ in }) { _, _, _ in
                configured += 1
            }
        }

        let host = NSHostingView(rootView: list(height: 56))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: host))
        XCTAssertEqual(table.rect(ofRow: 0).height, 168)
        XCTAssertEqual(table.rect(ofRow: 1).height, 56)
        XCTAssertEqual(table.view(atColumn: 0, row: 0, makeIfNecessary: true)?.identifier?.rawValue, "album")
        XCTAssertEqual(table.view(atColumn: 0, row: 1, makeIfNecessary: true)?.identifier?.rawValue, "track")

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            host.rootView = list(height: 36)
            host.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(table.rect(ofRow: 0).height, 168)
        XCTAssertEqual(table.rect(ofRow: 1).height, 36)
        table.scrollRowToVisible(2_000)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(table.rows(in: table.visibleRect).contains(2_000))
        XCTAssertEqual(table.rect(ofRow: 2_000).height, 36)
        XCTAssertEqual(table.view(atColumn: 0, row: 2_000, makeIfNecessary: false)?.identifier?.rawValue, "track")
        XCTAssertLessThan(configured, 100)
    }

    @MainActor
    func testVirtualTableScrollEndsAtLastRowAfterMountAndViewportChanges() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        func screen(showList: Bool, count: Int, rowHeight: CGFloat, bottomPadding: CGFloat = 0) -> some View {
            GeometryReader { geometry in
                if showList {
                    ScrollView(.horizontal) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 40)
                            VirtualTable(items: (0..<count).map { Track(id: String($0)) },
                                         width: 680, rowHeight: rowHeight, appearance: nil, configuration: false,
                                         scrollBottomPadding: bottomPadding,
                                         makeCell: { _ in NSView() }, layoutCell: { _ in }) { _, _, _ in }
                        }
                        .frame(width: 680, height: geometry.size.height)
                    }
                }
            }
        }

        let host = NSHostingView(rootView: screen(showList: false, count: 0, rowHeight: 56))
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        func checkBottom(count: Int, rowHeight: CGFloat, bottomPadding: CGFloat = 0) throws {
            host.rootView = screen(showList: true, count: count, rowHeight: rowHeight, bottomPadding: bottomPadding)
            host.layoutSubtreeIfNeeded()
            let table = try XCTUnwrap(findTable(in: host))
            let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
            let lastRow = table.rect(ofRow: count - 1)
            XCTAssertEqual(lastRow.maxY, CGFloat(count) * rowHeight, accuracy: 1)

            var proposed = clip.bounds
            proposed.origin.y = lastRow.maxY + clip.bounds.height
            let bottom = clip.constrainBoundsRect(proposed)
            XCTAssertEqual(clip.bounds.height, host.bounds.height - 40, accuracy: 1)
            XCTAssertEqual(bottom.maxY, max(lastRow.maxY + bottomPadding, clip.bounds.height), accuracy: 1)
        }

        try checkBottom(count: 80, rowHeight: 56)
        try checkBottom(count: 80, rowHeight: 36, bottomPadding: 36)
        window.setContentSize(NSSize(width: 620, height: 610))
        try checkBottom(count: 80, rowHeight: 36, bottomPadding: 36)
        try checkBottom(count: 6, rowHeight: 36)

        host.rootView = screen(showList: false, count: 0, rowHeight: 56)
        host.layoutSubtreeIfNeeded()
        try checkBottom(count: 80, rowHeight: 56)
    }

    @MainActor
    func testTracksDistinguishPendingAndFailedReadsFromAnEmptyLibrary() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SQLiteStore()
        let service = PlaybackService(repository: store, audio: SettingsAudio(),
                                      power: SettingsPower(), notifier: SettingsNotifier())
        let model = PlaybackModel(service: service)

        XCTAssertTrue(model.loading)
        XCTAssertNil(model.library)

        await model.refreshTracks()
        XCTAssertFalse(model.loading)
        XCTAssertNil(model.library)
        XCTAssertNotNil(model.errorMessage)

        try await store.open(url: directory.appendingPathComponent("storage.sqlite"))
        await model.refreshTracks()
        XCTAssertFalse(model.loading)
        XCTAssertEqual(model.library, [])

        let metadata = MetadataRead(track: Track(path: "/Music/fixture.mp3", title: "Fixture"), album: Album())
        let read = try LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id)
        try await store.persist(read)
        await model.refreshTracks()
        XCTAssertEqual(model.library?.map(\.id), [read.track.id])
        await store.close()
    }

    @MainActor
    func testContextClickKeepsSelectedRowsInDisplayOrderOrSwitchesToClickedRow() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 180),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let tracks = [Track(id: "a"), Track(id: "b"), Track(id: "c")]
        let opened = expectation(description: "Both native context clicks are delivered")
        opened.expectedFulfillmentCount = 2
        var clicked: [String] = []
        var selections: [[String]] = []
        window.contentView = NSHostingView(rootView: TrackTableViewport(
            tracks: tracks, columns: [.title], widths: [.title: 192], width: 240, viewport: 240, offset: 0,
            rowHeight: 56, compact: true, library: nil, currentID: nil, playing: false, favoritePending: [],
            palette: ThemePalette(theme: .light), locale: Locale(identifier: "en"),
            play: { _ in }, toggleFavorite: { _ in }, open: { _ in },
            showContextMenu: { track, selection, _ in
                clicked.append(track.id)
                selections.append(selection.map(\.id))
                opened.fulfill()
            }
        ))
        window.contentView?.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findTable(in: window.contentView))

        func click(row: Int, type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = []) throws {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 0, clickCount: 1, pressure: 1))
            _ = table.menu(for: event)
        }

        table.selectRowIndexes(IndexSet([0, 2]), byExtendingSelection: false)
        try click(row: 2, type: .rightMouseDown)
        try click(row: 1, type: .leftMouseDown, modifiers: .control)
        await fulfillment(of: [opened], timeout: 2)
        XCTAssertEqual(clicked, ["c", "b"])
        XCTAssertEqual(selections, [["a", "c"], ["b"]])
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 1))
    }

    @MainActor
    private func findTable(in view: NSView?) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view?.subviews.lazy.compactMap { self.findTable(in: $0) }.first
    }

    @MainActor
    func testQueuePlayingBarsReplaceIndexAndResetOnReuse() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 64),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let contentView = try XCTUnwrap(window.contentView)
        let row = QueueNativeRow(trailingInset: 14)
        row.frame = contentView.bounds
        contentView.addSubview(row)
        let cache = NSCache<NSString, CGImage>()
        func configure(current: Bool, playing: Bool = true, reduceMotion: Bool = false) {
            row.configure(Track(id: "track"), number: 7, isCurrent: current,
                          playing: playing, reduceMotion: reduceMotion,
                          palette: ThemePalette(theme: .light), locale: Locale(identifier: "en"),
                          library: nil, cache: cache)
        }
        configure(current: true)
        let indicator = try XCTUnwrap(row.layer?.sublayers?.compactMap { $0 as? TrackPlayingBars }.first)
        let bars = try XCTUnwrap(indicator.sublayers)
        let number = try XCTUnwrap(row.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "7" })
        XCTAssertTrue(number.isHidden)
        XCTAssertFalse(indicator.isHidden)
        XCTAssertEqual(bars.count, 3)
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: "transform.scale.y") is CAKeyframeAnimation })
        configure(current: true, playing: false)
        XCTAssertFalse(indicator.isHidden)
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: "transform.scale.y")?.duration == 0.4 })
        configure(current: true, reduceMotion: true)
        XCTAssertTrue(bars.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        configure(current: false)
        XCTAssertFalse(number.isHidden)
        XCTAssertTrue(indicator.isHidden)
        configure(current: true)
        row.removeFromSuperview()
        XCTAssertTrue(bars.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        row.prepareForReuse()
        XCTAssertTrue(indicator.isHidden)
        XCTAssertFalse(number.isHidden)
    }

    @MainActor
    func testPlayingBarsAndHoverPlayFollowTrackStateAndClearOnReuse() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 56),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let row = TrackNativeRow(frame: NSRect(x: 0, y: 0, width: 240, height: 56))
        window.contentView?.addSubview(row)
        let track = Track(id: "track")
        let cache = NSCache<NSString, CGImage>()

        func configure(currentID: String?, playing: Bool, reduceMotion: Bool = false) {
            let viewport = TrackTableViewport(
                tracks: [track], columns: [], widths: [:], width: 240, viewport: 240, offset: 0,
                rowHeight: 56, compact: true, library: nil, currentID: currentID,
                playing: playing, reduceMotion: reduceMotion, favoritePending: [],
                palette: ThemePalette(theme: .light), locale: Locale(identifier: "en"),
                play: { _ in }, toggleFavorite: { _ in }, open: { _ in }
            )
            row.positionPinnedColumns(viewport)
            row.configure(viewport, track: track, index: 0, cache: cache)
        }

        configure(currentID: track.id, playing: false)
        let number = try XCTUnwrap(row.button(.number))
        XCTAssertNil(row.button(.actions))
        let indicator = try XCTUnwrap(number.layer?.sublayers?.last)
        let bars = try XCTUnwrap(indicator.sublayers)
        func motion(_ bar: CALayer) -> CAAnimation? {
            bar.animation(forKey: "transform.scale.y")
        }
        func hoverEvent(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: NSPoint(x: 120, y: 28),
                                                 modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        let entered = try hoverEvent(.mouseEntered)
        let exited = try hoverEvent(.mouseExited)

        row.mouseEntered(with: entered)
        XCTAssertEqual(number.title, "")
        XCTAssertNil(number.image)
        XCTAssertFalse(indicator.isHidden)
        XCTAssertTrue(row.hitTest(NSPoint(x: 24, y: 28)) === number)
        XCTAssertEqual(bars.count, 3)
        XCTAssertTrue(bars.allSatisfy { $0.frame.maxY == indicator.bounds.maxY })
        configure(currentID: track.id, playing: true)
        for bar in bars {
            let rise = try XCTUnwrap(bar.animation(forKey: "rise") as? CABasicAnimation)
            let loop = try XCTUnwrap(motion(bar) as? CAKeyframeAnimation)
            XCTAssertEqual(rise.fromValue as? CGFloat, bar.transform.m22)
            XCTAssertGreaterThan(rise.duration, 0)
            XCTAssertEqual(rise.toValue as? CGFloat, loop.values?.first as? CGFloat)
            XCTAssertEqual(loop.beginTime, rise.beginTime + rise.duration)
            XCTAssertEqual(loop.repeatCount, .infinity)
        }

        configure(currentID: track.id, playing: false)
        XCTAssertFalse(indicator.isHidden)
        XCTAssertTrue(bars.allSatisfy { motion($0)?.duration == 0.4 && $0.transform.m22 == 0.3 })
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: "rise") == nil })

        configure(currentID: track.id, playing: true, reduceMotion: true)
        XCTAssertTrue(bars.allSatisfy { $0.animationKeys()?.isEmpty ?? true })

        configure(currentID: track.id, playing: true)
        row.removeFromSuperview()
        XCTAssertTrue(bars.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        window.contentView?.addSubview(row)
        XCTAssertTrue(bars.allSatisfy { motion($0)?.repeatCount == .infinity })
        row.prepareForReuse()
        XCTAssertTrue(indicator.isHidden)
        XCTAssertTrue(bars.allSatisfy { $0.animationKeys()?.isEmpty ?? true })

        configure(currentID: "other-track", playing: true)
        XCTAssertEqual(number.title, "1")
        XCTAssertTrue(indicator.isHidden)
        XCTAssertNil(number.image)

        row.mouseEntered(with: entered)
        XCTAssertEqual(number.title, "")
        XCTAssertNotNil(number.image)
        var activated: TrackColumn?
        row.activate = { activated = $0 }
        number.performClick(nil)
        XCTAssertEqual(activated, .number)

        configure(currentID: track.id, playing: true)
        XCTAssertNil(number.image)
        XCTAssertFalse(indicator.isHidden)
        configure(currentID: "other-track", playing: true)
        XCTAssertNotNil(number.image)
        row.mouseExited(with: exited)
        XCTAssertNil(number.image)
        XCTAssertEqual(number.title, "1")

        row.mouseEntered(with: entered)
        row.prepareForReuse()
        configure(currentID: nil, playing: false)
        XCTAssertNil(number.image)
        XCTAssertEqual(number.title, "1")
    }

    @MainActor
    func testAlbumLinkHitTargetFitsVisibleTitle() throws {
        let row = TrackNativeRow(frame: NSRect(x: 0, y: 0, width: 296, height: 56))
        let cache = NSCache<NSString, CGImage>()

        func configure(title: String, columnWidth: CGFloat) {
            let track = Track(id: "track", albumID: "album", albumTitle: title)
            let viewport = TrackTableViewport(
                tracks: [track], columns: [.album], widths: [.album: columnWidth],
                width: columnWidth + 48, viewport: columnWidth + 48, offset: 0,
                rowHeight: 56, compact: false, library: nil, currentID: nil, playing: false,
                favoritePending: [], palette: ThemePalette(theme: .light), locale: Locale(identifier: "en"),
                play: { _ in }, toggleFavorite: { _ in }, open: { _ in }
            )
            row.positionPinnedColumns(viewport)
            row.configure(viewport, track: track, index: 0, cache: cache)
        }

        configure(title: "Album", columnWidth: 200)
        let button = try XCTUnwrap(row.button(.album))
        XCTAssertTrue(row.hitTest(NSPoint(x: 60, y: 28)) === button)
        XCTAssertFalse(row.hitTest(NSPoint(x: 160, y: 28)) === button)
        XCTAssertFalse(row.hitTest(NSPoint(x: 60, y: 46)) === button)

        configure(title: "An album title wider than its column", columnWidth: 64)
        XCTAssertTrue(row.hitTest(NSPoint(x: 102, y: 28)) === button)
        XCTAssertFalse(row.hitTest(NSPoint(x: 108, y: 28)) === button)
    }

    @MainActor
    func testTrackMetadataLinksOpenTheirOwnIDsAndResetOnRowReuse() throws {
        let row = TrackNativeRow(frame: NSRect(x: 0, y: 0, width: 800, height: 56))
        let cache = NSCache<NSString, CGImage>()
        var opened: [SidebarDestination] = []

        func configure(_ track: Track) {
            let viewport = TrackTableViewport(
                tracks: [track], columns: [.artist, .genre, .albumArtist, .composer],
                widths: [.artist: 160, .genre: 180, .albumArtist: 212, .composer: 200],
                width: 800, viewport: 800, offset: 0, rowHeight: 56, compact: true, library: nil,
                currentID: nil, playing: false, favoritePending: [], palette: ThemePalette(theme: .light),
                locale: Locale(identifier: "en"), play: { _ in }, toggleFavorite: { _ in }, open: { opened.append($0) }
            )
            row.positionPinnedColumns(viewport)
            row.configure(viewport, track: track, index: 0, cache: cache)
        }

        func visibleLinks() -> [LibraryTableLinkButton] {
            row.subviews.flatMap(\.subviews).compactMap { $0 as? LibraryTableLinkButton }.filter { !$0.isHidden }
        }

        configure(Track(id: "a", artists: [.init(id: "performer", name: "Performer")],
                        albumArtists: [.init(id: "album-credit", name: "Album Credit")],
                        genres: [.init(id: "jazz", name: "Jazz", normalizationKey: "jazz"),
                                 .init(id: "soul", name: "Soul", normalizationKey: "soul")],
                        composers: [.init(id: "bach", name: "Bach", normalizationKey: "bach"),
                                    .init(id: "satie", name: "Satie", normalizationKey: "satie")]))
        XCTAssertEqual(visibleLinks().map(\.title), ["Performer", "Jazz", "Soul", "Album Credit", "Bach", "Satie"])
        for link in visibleLinks() { link.performClick(nil) }
        XCTAssertEqual(opened, [.artist("performer", "Performer"), .genre("jazz", "Jazz"),
                                .genre("soul", "Soul"), .artist("album-credit", "Album Credit"),
                                .composer("bach", "Bach"), .composer("satie", "Satie")])

        row.prepareForReuse()
        configure(Track(id: "b", rawAlbumArtistNames: "Unlinked Credit", rawGenreNames: "Unlinked Genre",
                        rawComposerNames: "Unlinked Composer"))
        XCTAssertTrue(visibleLinks().isEmpty)
        let labels = row.subviews.flatMap(\.subviews).compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
        XCTAssertTrue(labels.contains { $0.stringValue == "Unlinked Credit" })
        XCTAssertTrue(labels.contains { $0.stringValue == "Unlinked Genre" })
        XCTAssertTrue(labels.contains { $0.stringValue == "Unlinked Composer" })

        configure(Track(id: "c", composers: [.init(id: "other", name: "Bach", normalizationKey: "other")]))
        try XCTUnwrap(visibleLinks().first).performClick(nil)
        XCTAssertEqual(opened.last, .composer("other", "Bach"))
    }

    func testColumnPreferencesRetainRequiredTitleAndStoredOrder() throws {
        var options = TrackTableOptions()
        options.visible = [.year]
        options.order = [.year, .year]
        options.widths[.year] = 92
        let data = try JSONEncoder().encode(options)
        var restored = try JSONDecoder().decode(TrackTableOptions.self, from: data)
        XCTAssertEqual(restored.columns, [.year, .title])
        XCTAssertEqual(restored.widths[.year], 92)
        XCTAssertTrue(TrackColumn.number.required && TrackColumn.actions.required)
        restored.visible.formUnion([.releaseDate, .originalDate])
        XCTAssertEqual(restored.columns, [.year, .title, .releaseDate, .originalDate])
        restored.visible.insert(.composer)
        XCTAssertTrue(restored.columns.contains(.composer))
    }

    func testTrackColumnsFillViewportWithAutomaticOrStoredWidths() {
        var options = TrackTableOptions(visible: [.genre], widths: [.title: 240, .genre: 160])
        let wide = options.layoutWidths(for: 800)
        XCTAssertEqual(wide, [.number: 48, .title: 240, .genre: 512])
        XCTAssertEqual(options.layoutWidths(for: 320), [.number: 48, .title: 240, .genre: 160])

        options.widths.removeValue(forKey: .title)
        XCTAssertEqual(options.layoutWidths(for: 800), [.number: 48, .title: 592, .genre: 160])
    }

    func testSortCyclePreservesTiesAndFilteredPlaybackOrder() async throws {
        let tracks = [
            Track(id: "a", title: "Đường", releaseDate: "2020-12-15", originalDate: "1990"),
            Track(id: "b", title: "Other", albumTitle: "Đường", releaseDate: "2010"),
            Track(id: "c", title: "Other", releaseDate: "2000"),
            Track(id: "d", title: "Other", releaseDate: "2020", rawArtistNames: "Đường"),
        ]
        let locale = Locale(identifier: "vi")
        var options = TrackTableOptions()
        options.cycle(.year)
        let ascending = try await TrackTableOptions.display(tracks, query: "DUONG", sort: options.sort,
                                                           descending: options.descending, locale: locale)
        XCTAssertEqual(ascending.map(\.id), ["b", "a", "d"])
        options.cycle(.year)
        let descending = try await TrackTableOptions.display(tracks, query: "DUONG", sort: options.sort,
                                                            descending: options.descending, locale: locale)
        XCTAssertEqual(descending.map(\.id), ["a", "d", "b"])
        options.cycle(.year)
        XCTAssertNil(options.sort)
        let original = try await TrackTableOptions.display(tracks, query: "DUONG", sort: options.sort,
                                                          descending: options.descending, locale: locale)
        XCTAssertEqual(original.map(\.id), ["a", "b", "d"])
    }

    func testComposerSortCyclesAndKeepsEqualCreditsInLibraryOrder() async throws {
        let tracks = [
            Track(id: "b", rawComposerNames: "Bach"),
            Track(id: "a", rawComposerNames: "Adele"),
            Track(id: "tie", rawComposerNames: "Bach"),
        ]
        let locale = Locale(identifier: "en")
        var options = TrackTableOptions()
        for ids in [["a", "b", "tie"], ["b", "tie", "a"], ["b", "a", "tie"]] {
            options.cycle(.composer)
            let result = try await TrackTableOptions.display(tracks, query: "", sort: options.sort,
                                                              descending: options.descending, locale: locale)
            XCTAssertEqual(result.map(\.id), ids)
        }
    }

    func testDateSortsUseStoredPrecisionAndKeepTiesStable() async throws {
        let tracks = [
            Track(id: "day", releaseDate: "2024-06-15", originalDate: "1999-01"),
            Track(id: "month", releaseDate: "2024-06", originalDate: "1998"),
            Track(id: "year", releaseDate: "2024", originalDate: "2000"),
            Track(id: "tie", releaseDate: "2024-06", originalDate: "1999"),
            Track(id: "unknown"),
        ]
        let locale = Locale(identifier: "vi")
        let cases: [(TrackColumn, [String], [String])] = [
            (.releaseDate, ["unknown", "year", "month", "tie", "day"], ["day", "month", "tie", "year", "unknown"]),
            (.originalDate, ["unknown", "month", "tie", "day", "year"], ["year", "day", "tie", "month", "unknown"]),
        ]
        for (column, ascending, descending) in cases {
            var options = TrackTableOptions()
            options.cycle(column)
            let first = try await TrackTableOptions.display(tracks, query: "", sort: options.sort,
                                                            descending: options.descending, locale: locale)
            XCTAssertEqual(first.map(\.id), ascending)
            options.cycle(column)
            let second = try await TrackTableOptions.display(tracks, query: "", sort: options.sort,
                                                             descending: options.descending, locale: locale)
            XCTAssertEqual(second.map(\.id), descending)
        }
    }

    func testDateSortsUseTrackAndAlbumFallbacksAndKeepUnknownDatesNewestFirst() async throws {
        let earlier = Date(timeIntervalSince1970: 1)
        let later = Date(timeIntervalSince1970: 2)
        let tracks = [
            Track(id: "older", title: "A", dateAdded: earlier),
            Track(id: "track", releaseDate: "2021-06", originalDate: "1980", albumReleaseDate: "1970"),
            Track(id: "newer-z", title: "Z", dateAdded: later),
            Track(id: "original", originalDate: "2010", albumReleaseDate: "1960"),
            Track(id: "album", albumReleaseDate: "2000-05-15", albumOriginalDate: "1990-09"),
            Track(id: "newer-a", title: "A", dateAdded: later),
            Track(id: "release", releaseDate: "2005-12", albumOriginalDate: "1970"),
            Track(id: "album-release", albumReleaseDate: "2015"),
        ]
        let unknown = ["newer-a", "newer-z", "older"]
        let cases: [(TrackColumn, [String])] = [
            (.year, ["album", "release", "original", "album-release", "track"]),
            (.releaseDate, ["album", "release", "original", "album-release", "track"]),
            (.originalDate, ["track", "album", "release", "original", "album-release"]),
        ]
        for (column, known) in cases {
            let locale = Locale(identifier: "en")
            let ascending = try await TrackTableOptions.display(tracks, query: "", sort: column,
                                                                descending: false, locale: locale)
            let descending = try await TrackTableOptions.display(tracks, query: "", sort: column,
                                                                 descending: true, locale: locale)
            XCTAssertEqual(ascending.map(\.id), unknown + known)
            XCTAssertEqual(descending.map(\.id), Array(known.reversed()) + unknown)
        }
    }
}

@Observable @MainActor
private final class DrawerResizeTestState {
    var inset: CGFloat = 0
    @ObservationIgnored var didLayout: ((CGFloat) -> Void)?
}

private struct DrawerResizeTestView: View {
    let state: DrawerResizeTestState
    var interpolatesLayout = true

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal) {
                VirtualTable(items: [Track(id: "fixture")], width: geometry.size.width,
                             rowHeight: 56, appearance: nil, configuration: false,
                             makeCell: { _ in NSTextField(labelWithString: "Fixture") },
                             layoutCell: { _ in state.didLayout?(geometry.size.width) },
                             configureCell: { _, _, _ in })
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(DrawerContentInset(width: state.inset, interpolatesLayout: interpolatesLayout))
    }
}

private final class TableDragTestWindow: NSWindow {
    var dragEvents: [NSEvent] = []

    override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?,
                            inMode mode: RunLoop.Mode, dequeue: Bool) -> NSEvent? {
        if !dragEvents.isEmpty { return dragEvents.removeFirst() }
        return super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: dequeue)
    }
}
