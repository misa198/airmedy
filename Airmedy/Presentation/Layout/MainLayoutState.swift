import SwiftUI

@Observable
final class MainLayoutState {
    enum Drawer: String, CaseIterable, Identifiable {
        case queue, lyrics, trackInfo

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .queue: "player.queue"
            case .lyrics: "player.lyrics"
            case .trackInfo: "player.track_info"
            }
        }

        var symbol: String {
            switch self {
            case .queue: "list.bullet"
            case .lyrics: "quote.bubble"
            case .trackInfo: "music.note"
            }
        }
    }

    var metadataEditTrack: Track?
    private var pendingMetadataEdit: Track?

    func requestMetadataEdit(_ track: Track) {
        pendingMetadataEdit = track
        if !isFullscreenPlayerOpen { completeMetadataEditPresentation() }
    }

    func completeMetadataEditPresentation() {
        guard !isFullscreenPlayerOpen, let track = pendingMetadataEdit else { return }
        pendingMetadataEdit = nil
        metadataEditTrack = track
    }

    func cancelMetadataEdit() {
        pendingMetadataEdit = nil
        metadataEditTrack = nil
    }

    var fullscreenPanel: Drawer?

    func showTrackInfo(_ track: Track?) {
        guard let track else { return }
        trackInfoTrack = track
        isFullscreenPlayerOpen = false
        drawer = .trackInfo
    }

    var isFullscreenPlayerOpen = false {
        didSet {
            if isFullscreenPlayerOpen && !oldValue { fullscreenPanel = nil }
        }
    }

    var destination: SidebarDestination = .home {
        didSet {
            if destination != .settings { settingsCategory = .general }
            guard destination != oldValue, !returningFromDetail else { return }
            switch destination {
            case .album, .artist, .genre, .composer: detailBackPath.append(oldValue)
            default: detailBackPath.removeAll()
            }
        }
    }
    private var detailBackPath: [SidebarDestination] = []
    private var returningFromDetail = false

    var keepsAlbumsBrowser: Bool {
        destination == .albums || detailBackPath.first == .albums
    }

    func goBackFromDetail() {
        let fallback = destination.sidebarSelection
        guard fallback != destination else { return }
        returningFromDetail = true
        defer { returningFromDetail = false }
        destination = detailBackPath.popLast() ?? fallback
    }
    private(set) var settingsCategory: SettingsCategory = .general
    private(set) var settingsRequest = 0

    func showGeneralSettings() {
        showSettings(.general)
    }

    func showSettings(_ category: SettingsCategory) {
        isFullscreenPlayerOpen = false
        destination = .settings
        settingsCategory = category
        settingsRequest += 1
    }

    private(set) var sidebarWidth: CGFloat
    private(set) var drawer: Drawer?
    private(set) var trackInfoTrack: Track?
    private let preferences: UserDefaults
    static let sidebarWidthKey = "layout.sidebarWidth"

    init(preferences: UserDefaults) {
        self.preferences = preferences
        let saved = preferences.object(forKey: Self.sidebarWidthKey) as? NSNumber
        let width = saved?.doubleValue ?? .nan
        sidebarWidth = width.isFinite && (180...260).contains(width) ? width : 250
    }

    func resizeSidebar(to width: CGFloat) {
        guard width.isFinite else { return }
        sidebarWidth = min(260, max(180, width))
    }

    func saveSidebarWidth() {
        preferences.set(Double(sidebarWidth), forKey: Self.sidebarWidthKey)
    }

    func toggleDrawer(_ panel: Drawer) {
        guard panel != .trackInfo else { return }
        if drawer == panel { closeDrawer() }
        else {
            trackInfoTrack = nil
            drawer = panel
        }
    }

    func closeDrawer() {
        drawer = nil
        trackInfoTrack = nil
    }
}

private struct MainLayoutFocusKey: FocusedValueKey {
    typealias Value = MainLayoutState
}

extension FocusedValues {
    var mainLayout: MainLayoutState? {
        get { self[MainLayoutFocusKey.self] }
        set { self[MainLayoutFocusKey.self] = newValue }
    }
}
