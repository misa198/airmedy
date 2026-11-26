import AppKit
import SwiftUI

@Observable
final class HomeOverviewModel {
    private(set) var overview: HomeOverview?
    private(set) var failed = false
    private var request = 0

    func load(_ fetch: () async throws -> HomeOverview) async {
        request += 1
        let current = request
        failed = false
        do {
            let result = try await fetch()
            guard !Task.isCancelled, current == request else { return }
            overview = result
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, current == request else { return }
            failed = true
        }
    }
}

struct HomeView: View {
    private enum Tab: Hashable { case overview, analytics }

    @Environment(\.openTrackInfo) private var openTrackInfo
    @Environment(\.createPlaylistFromTracks) private var createPlaylist
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = HomeOverviewModel()
    @State private var tab: Tab = .overview
    @State private var refresh = 0
    @State private var presenter = LiquidGlassContextMenuPresenter()
    @State private var artwork: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 32
        return cache
    }()
    let library: LibraryService
    let player: PlaybackModel
    let playlists: PlaylistService?
    let analytics: AnalyticsService?
    let pairing: PairingService?
    let open: (SidebarDestination) -> Void
    let openLibrarySettings: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    let width = max(0, geometry.size.width - 64)
                    if tab == .analytics, let analytics {
                        HomeAnalyticsView(analytics: analytics, library: library, player: player, playlists: playlists,
                                          pairing: pairing, width: width, open: open)
                            .padding(.top, 32)
                    } else {
                        overview(width: width, height: geometry.size.height)
                    }
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .animation(nil, value: geometry.size.width)
            .accessibilityIdentifier("home.content")
        }
    }

    private func overview(width: CGFloat, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let overview = model.overview, !overview.isEmpty {
                if model.failed {
                    failure.padding(.top, 24)
                }
                LazyVStack(alignment: .leading, spacing: 64) {
                    carousel("home.keep_listening", symbol: "clock.arrow.circlepath", tracks: overview.recentlyPlayed, width: width)
                    carousel("home.smart_mix", symbol: "trophy", tracks: overview.mostListened, width: width)
                    carousel("home.forgotten", symbol: "sparkles", tracks: overview.leastListened, width: width)
                }
                .padding(.top, 64)
            } else {
                emptyOrLoading.frame(maxWidth: .infinity, minHeight: max(0, height - 180))
            }
        }
        .task {
            var first = true
            for await snapshot in await library.updates() {
                guard !Task.isCancelled else { return }
                if first || (!snapshot.busy && [.complete, .cancelled, .failed].contains(snapshot.phase)) {
                    refresh += 1
                }
                first = false
            }
        }
        .task {
            for await _ in await library.favoriteChanges() {
                guard !Task.isCancelled else { return }
                refresh += 1
            }
        }
        .task(id: refresh) {
            guard refresh > 0 else { return }
            await model.load { try await library.homeOverview() }
        }
        .onDisappear {
            refresh = 0
            presenter.closeImmediately()
        }
    }

    private var header: some View {
        let hour = Calendar.current.component(.hour, from: .now)
        let greeting: LocalizedStringKey = switch hour {
        case 0..<12: "home.greeting.morning"
        case 12..<17: "home.greeting.afternoon"
        case 17..<21: "home.greeting.evening"
        default: "home.greeting.night"
        }
        let subtitles: [LocalizedStringKey] = ["home.greeting.welcome", "home.greeting.ready", "home.greeting.discover"]
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(tab == .overview ? greeting : "analytics.title")
                    .font(.system(size: 36, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(tab == .overview ? "home.greeting" : "home.analytics.title")
                Text(tab == .overview ? subtitles[hour % subtitles.count] : "analytics.subtitle")
                    .font(.title2)
                    .foregroundStyle(palette.muted)
            }
            Spacer(minLength: 0)
            if analytics != nil { tabSwitcher }
        }
    }

    private var tabSwitcher: some View {
        let selection = Binding<Tab?>(get: { tab }, set: { if let value = $0 { tab = value } })
        return LiquidGlassTabGroup<Tab>(selection: selection, options: [.overview, .analytics],
            title: { $0 == .overview ? "analytics.overview" : "analytics.title" },
            systemImage: { $0 == .overview ? "house" : "chart.bar.xaxis" },
            identifier: { $0 == .overview ? "home.overview.tab" : "home.analytics.tab" },
            wrapsInGlass: false, buttonSize: 32, iconSize: 16, allowsDeselection: false, usesThemeSelection: true)
            .padding(4)
            .glassEffect(in: Capsule())
            .fixedSize()
    }

    @ViewBuilder private var emptyOrLoading: some View {
        if model.failed {
            failure
        } else if model.overview != nil {
            ContentUnavailableView {
                Label {
                    Text("home.empty.title")
                } icon: {
                    Image(systemName: "folder")
                        .foregroundStyle(palette.muted)
                }
            } description: {
                Text("home.empty.description")
            } actions: {
                Button(action: openLibrarySettings) {
                    Label {
                        Text("home.empty.action")
                            .font(.system(size: 15, weight: .medium))
                    } icon: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 17, weight: .medium))
                    }
                    .frame(minWidth: 160, minHeight: 36)
                }
                .buttonStyle(HomeSettingsButtonStyle())
                .accessibilityIdentifier("home.librarySettings")
            }
        } else {
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel(Text("storage.loading"))
        }
    }

    private var failure: some View {
        HStack {
            Label("library.error.title", systemImage: "exclamationmark.circle")
            Button("storage.retry") { refresh += 1 }
        }
        .accessibilityIdentifier("home.loadError")
    }

    @ViewBuilder
    private func carousel(_ title: LocalizedStringKey, symbol: String, tracks: [Track], width: CGFloat) -> some View {
        if let first = tracks.first {
            PagedCarousel(title: title, symbol: symbol, items: tracks, width: width, play: {
                player.playTableTracks(tracks.map(\.id), start: first.id)
            }) { track in
                HomeTrackCard(track: track, palette: palette, locale: locale, reduceMotion: reduceMotion) {
                    cell in configure(cell, track: track)
                }
                .equatable()
            }
        }
    }

    private func configure(_ cell: RecentlyAddedGridCell, track: Track) {
        cell.configure(track: track, palette: palette, locale: locale, library: library, artwork: artwork,
                       reduceMotion: reduceMotion, open: open,
                       play: { player.playTableTracks([track.id], start: track.id) },
                       accessibilityActions: [NSAccessibilityCustomAction(
                           name: String(localized: "track_table.actions", locale: locale)
                       ) { [weak cell] in cell?.showContextMenu() ?? false }]) { point in
            let actions = TrackContextMenu.Actions(track: track, selection: [track], model: player,
                                                   allowsFavorites: true, open: open, openTrackInfo: openTrackInfo)
            TrackContextMenu.present(actions, playlists: playlists, createPlaylist: createPlaylist?.handler, at: point,
                                     palette: palette, locale: locale, reduceMotion: reduceMotion, using: presenter)
        }
    }
}

private struct HomeSettingsButtonStyle: ButtonStyle {
    @Environment(\.themePalette) private var palette
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18)

        configuration.label
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .foregroundStyle(palette.accentForeground)
            .background(palette.accent, in: shape)
            .overlay { shape.strokeBorder(palette.accentForeground, lineWidth: isFocused ? 2 : 0) }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

private struct HomeTrackCard: NSViewControllerRepresentable, Equatable {
    let track: Track
    let palette: ThemePalette
    let locale: Locale
    let reduceMotion: Bool
    let configure: (RecentlyAddedGridCell) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.track == rhs.track && lhs.palette == rhs.palette && lhs.locale == rhs.locale
            && lhs.reduceMotion == rhs.reduceMotion
    }

    func makeNSViewController(context: Context) -> RecentlyAddedGridCell { RecentlyAddedGridCell() }
    func updateNSViewController(_ cell: RecentlyAddedGridCell, context: Context) { configure(cell) }
    static func dismantleNSViewController(_ cell: RecentlyAddedGridCell, coordinator: ()) { cell.endDisplay() }
}
