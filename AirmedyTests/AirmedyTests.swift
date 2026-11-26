import XCTest
import AppKit
@testable import Airmedy

@MainActor
final class AirmedyTests: XCTestCase {
    func testSidebarSymbolsExist() {
        let destinations = SidebarDestination.library + [.search, .allPlaylists, .playlist("playlist-id"), .settings]
        for destination in destinations {
            XCTAssertNotNil(NSImage(systemSymbolName: destination.symbol, accessibilityDescription: nil), destination.symbol)
        }
    }

    func testAlbumDetailSelectsAlbumsInSidebar() {
        XCTAssertEqual(SidebarDestination.album("album-id", "Album title").sidebarSelection, .albums)
        XCTAssertEqual(SidebarDestination.albums.sidebarSelection, .albums)
        XCTAssertEqual(SidebarDestination.search.sidebarSelection, .search)
    }

    private func withPreferences(_ test: (UserDefaults) -> Void) {
        let suite = "Airmedy.LayoutTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        test(preferences)
    }

    func testSidebarRestoresOnlyValidWidths() {
        withPreferences { preferences in
            XCTAssertEqual(MainLayoutState(preferences: preferences).sidebarWidth, 250)
            for width in [180.0, 240.5, 260.0] {
                preferences.set(width, forKey: MainLayoutState.sidebarWidthKey)
                XCTAssertEqual(MainLayoutState(preferences: preferences).sidebarWidth, width)
            }
            for invalid in [179.0, 261.0, Double.infinity, Double.nan, "240", true] as [Any] {
                preferences.set(invalid, forKey: MainLayoutState.sidebarWidthKey)
                XCTAssertEqual(MainLayoutState(preferences: preferences).sidebarWidth, 250)
            }
        }
    }

    func testResizeClampsAndSavesOnlyWhenFinished() {
        withPreferences { preferences in
            let layout = MainLayoutState(preferences: preferences)
            layout.resizeSidebar(to: 100)
            XCTAssertEqual(layout.sidebarWidth, 180)
            layout.resizeSidebar(to: 300)
            XCTAssertEqual(layout.sidebarWidth, 260)
            layout.resizeSidebar(to: .nan)
            XCTAssertEqual(layout.sidebarWidth, 260)
            XCTAssertNil(preferences.object(forKey: MainLayoutState.sidebarWidthKey))
            layout.saveSidebarWidth()
            XCTAssertEqual(MainLayoutState(preferences: preferences).sidebarWidth, 260)
        }
    }

    func testMetadataEditorWaitsForFullscreenDismissalAndPreservesNewerRequests() {
        withPreferences { preferences in
            let layout = MainLayoutState(preferences: preferences)
            let first = Track(id: "first")
            let newer = Track(id: "newer")
            layout.isFullscreenPlayerOpen = true
            layout.requestMetadataEdit(first)
            layout.completeMetadataEditPresentation()
            XCTAssertNil(layout.metadataEditTrack)
            layout.isFullscreenPlayerOpen = false
            layout.completeMetadataEditPresentation()
            XCTAssertEqual(layout.metadataEditTrack?.id, first.id)

            layout.requestMetadataEdit(newer)
            layout.completeMetadataEditPresentation()
            XCTAssertEqual(layout.metadataEditTrack?.id, newer.id)
            XCTAssertNil(MainLayoutState(preferences: preferences).metadataEditTrack)
        }
    }

    func testCancelledMetadataRequestDoesNotPresentAfterFullscreenDismisses() {
        withPreferences { preferences in
            let layout = MainLayoutState(preferences: preferences)
            layout.isFullscreenPlayerOpen = true
            layout.requestMetadataEdit(Track(id: "track"))
            layout.cancelMetadataEdit()
            layout.isFullscreenPlayerOpen = false
            layout.completeMetadataEditPresentation()
            XCTAssertNil(layout.metadataEditTrack)
        }
    }

    func testFullscreenIsWindowLocalAndSettingsDismissesIt() {
        withPreferences { preferences in
            let layout = MainLayoutState(preferences: preferences)
            layout.toggleDrawer(.queue)
            layout.destination = .tracks
            layout.isFullscreenPlayerOpen = true
            XCTAssertFalse(MainLayoutState(preferences: preferences).isFullscreenPlayerOpen)
            layout.isFullscreenPlayerOpen = false
            XCTAssertEqual(layout.destination, .tracks)
            XCTAssertEqual(layout.drawer, .queue)
            layout.isFullscreenPlayerOpen = true
            layout.showGeneralSettings()
            XCTAssertFalse(layout.isFullscreenPlayerOpen)
            XCTAssertEqual(layout.destination, .settings)
        }
    }

    func testDrawersToggleReplaceAndCloseWithoutRestoring() {
        withPreferences { preferences in
            let layout = MainLayoutState(preferences: preferences)
            XCTAssertNil(layout.drawer)
            for panel in [MainLayoutState.Drawer.queue, .lyrics] {
                layout.toggleDrawer(panel)
                XCTAssertEqual(layout.drawer, panel)
                layout.toggleDrawer(panel)
                XCTAssertNil(layout.drawer)
            }
            layout.toggleDrawer(.queue)
            layout.toggleDrawer(.lyrics)
            XCTAssertEqual(layout.drawer, .lyrics)
            layout.showTrackInfo(nil)
            XCTAssertEqual(layout.drawer, .lyrics)
            let selected = Track(id: "selected")
            layout.showTrackInfo(selected)
            XCTAssertEqual(layout.drawer, .trackInfo)
            XCTAssertEqual(layout.trackInfoTrack, selected)
            layout.showTrackInfo(Track(id: "replacement"))
            XCTAssertEqual(layout.drawer, .trackInfo)
            XCTAssertEqual(layout.trackInfoTrack?.id, "replacement")
            XCTAssertNil(MainLayoutState(preferences: preferences).drawer)
            layout.closeDrawer()
            XCTAssertNil(layout.drawer)
            XCTAssertNil(layout.trackInfoTrack)
        }
    }
}
