import SwiftUI

private let analyticsCardShape = RoundedRectangle(cornerRadius: 16)

@Observable
final class HomeInsightsLoad<Filter: Equatable, Value> {
    private var filter: Filter?
    private var request = 0
    private(set) var snapshot: (filter: Filter, value: Value)?
    private var failed = false
    private(set) var loading = false

    func hasFailed(for filter: Filter) -> Bool { self.filter == filter && failed }

    func load(_ filter: Filter, fetch: () async throws -> Value) async {
        guard !Task.isCancelled else { return }
        request += 1
        let current = request
        self.filter = filter
        failed = false
        loading = true
        defer { if current == request { loading = false } }
        do {
            let value = try await fetch()
            guard !Task.isCancelled, current == request else { return }
            snapshot = (filter, value)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, current == request else { return }
            failed = true
        }
    }
}

struct HomeAnalyticsView: View {
    let analytics: AnalyticsService
    let library: LibraryService
    let player: PlaybackModel
    let playlists: PlaylistService?
    let pairing: PairingService?
    let width: CGFloat
    let open: (SidebarDestination) -> Void
    private let cardSpacing: CGFloat = 12

    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @State private var libraryRange = ListeningRange.sevenDays
    @State private var listeningRange = ListeningRange.sevenDays
    @State private var source = ListeningSource.all
    @State private var devices: [TrustedMobileDevice] = []
    @State private var libraryLoad = HomeInsightsLoad<ListeningRange, LibraryInsights>()
    @State private var listeningLoad = HomeInsightsLoad<ListeningFilter, ListeningInsights>()
    @State private var libraryRefresh = 0
    @State private var listeningRefresh = 0
    @State private var expanded = false
    @State private var trackOptions = TrackTableOptions.analytics

    private struct ListeningFilter: Equatable {
        let range: ListeningRange
        let source: ListeningSource
    }

    var body: some View {
        let libraryRange = self.libraryRange
        let filter = ListeningFilter(range: listeningRange, source: source)
        LazyVStack(alignment: .leading, spacing: 32) {
            librarySection(range: libraryRange)
            listeningSection(filter: filter)
        }
        .foregroundStyle(palette.text)
        .task(id: Request(filter: libraryRange, refresh: libraryRefresh)) {
            await libraryLoad.load(libraryRange) { try await analytics.libraryInsights(range: libraryRange) }
        }
        .task(id: Request(filter: filter, refresh: listeningRefresh)) {
            await listeningLoad.load(filter) { try await analytics.listeningInsights(range: filter.range, source: filter.source) }
        }
        .task { await observeLibrary() }
        .task { await observePlaylists() }
        .task { await observeDevices() }
    }

    private struct Request<Filter: Equatable>: Equatable {
        let filter: Filter
        let refresh: Int
    }

    private func observeLibrary() async {
        var first = true
        for await update in await library.updates() {
            guard !Task.isCancelled else { return }
            if !first && !update.busy && [.complete, .cancelled, .failed].contains(update.phase) {
                libraryRefresh += 1
                listeningRefresh += 1
            }
            first = false
        }
    }

    private func observePlaylists() async {
        guard let playlists else { return }
        for await change in await playlists.changes() where change == .playlists {
            guard !Task.isCancelled else { return }
            libraryRefresh += 1
        }
    }

    private func observeDevices() async {
        guard let pairing else { return }
        let updates = await pairing.updates()
        await loadDevices(from: pairing)
        for await event in updates {
            guard !Task.isCancelled else { return }
            if event == .devicesChanged { await loadDevices(from: pairing) }
            if event == .statusChanged, source == .desktop { listeningRefresh += 1 }
        }
    }

    private func loadDevices(from pairing: PairingService) async {
        do {
            let trusted = try await pairing.trustedDevices()
            guard !Task.isCancelled else { return }
            devices = trusted
            if case .device(let id) = source, !trusted.contains(where: { $0.id == id }) {
                source = .all
            }
        } catch {
            // Keep the last device list on failure. The all/desktop filters still work.
        }
    }

    private func librarySection(range: ListeningRange) -> some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            sectionHeader("analytics.library_section") {
                periodTabs($libraryRange, label: "analytics.library_section")
                    .accessibilityIdentifier("home.analytics.libraryRange")
            }
            sectionResult(libraryLoad, filter: range, retry: { libraryRefresh += 1 }) { insights, loadedRange in
                let columns = width >= 630 ? 4 : width >= 320 ? 2 : 1
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns), spacing: 12) {
                    metric("analytics.library_size", icon: "internaldrive", value: insights.bytes.formatted(.byteCount(style: .file).locale(locale)))
                    metric("analytics.total_albums", icon: "opticaldisc", value: number(insights.albums))
                    metric("analytics.total_artists", icon: "person.2", value: number(insights.artists))
                    metric("analytics.total_playlists", icon: "music.note.list", value: number(insights.playlists))
                }
                adaptiveRow(minimumWidth: 645) {
                    HomeAnalyticsCard("analytics.library_growth", icon: "chart.line.uptrend.xyaxis") {
                        let hasGrowth = insights.tracks > 0 && !insights.growth.isEmpty
                        if hasGrowth {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                figure(number(insights.tracks))
                                Text("analytics.library_tracks").foregroundStyle(palette.muted)
                            }
                        }
                        HomeAnalyticsTimeline(points: insights.growth, kind: .growth, range: loadedRange,
                                              emptyMessage: hasGrowth ? nil : "analytics.no_library_growth")
                    }
                    HomeAnalyticsCard("analytics.quality", icon: "waveform") {
                        let slices = AnalyticsQuality.allCases.enumerated().compactMap { index, quality -> HomeAnalyticsSlice? in
                            guard let count = insights.quality[quality], count > 0 else { return nil }
                            return .init(id: quality.rawValue, title: localized("analytics.quality_\(quality.rawValue)"),
                                         value: count, color: HomeAnalyticsSlice.colors[index])
                        }.sorted { $0.value == $1.value ? $0.id < $1.id : $0.value > $1.value }
                        donut(slices, empty: "analytics.no_audio_quality")
                    }
                }
            }
        }
    }

    private func listeningSection(filter: ListeningFilter) -> some View {
        let minimumRowWidth: CGFloat = 790
        let trailingCardWidth = width >= minimumRowWidth ? (width - 2 * cardSpacing) / 3 : nil
        return LazyVStack(alignment: .leading, spacing: 16) {
            sectionHeader("analytics.listening_section") {
                HStack(spacing: 8) {
                    LiquidGlassIconButton(title: "analytics.refresh", systemImage: "arrow.clockwise",
                                          action: { listeningRefresh += 1 })
                        .help(Text("analytics.refresh"))
                        .disabled(listeningLoad.loading)
                        .accessibilityIdentifier("home.analytics.refresh")
                    LiquidGlassSelect("analytics.all_devices", selection: deviceSelection,
                                      options: [.all, .desktop] + devices.map { .device($0.id) },
                                      identifier: "home.analytics.device", glassTrigger: true) { source, locale in
                        switch source {
                        case .all: String(localized: "analytics.all_devices", locale: locale)
                        case .desktop: String(localized: "analytics.this_device", locale: locale)
                        case .device(let id): devices.first { $0.id == id }?.displayName ?? id
                        }
                    }
                    .frame(width: 145)
                    periodTabs($listeningRange, label: "analytics.listening_section")
                        .accessibilityIdentifier("home.analytics.listeningRange")
                }
            }
            sectionResult(listeningLoad, filter: filter, retry: { listeningRefresh += 1 }) { insights, loadedFilter in
                adaptiveRow(minimumWidth: minimumRowWidth) {
                    HomeAnalyticsCard("analytics.total_time", icon: "clock") {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if insights.seconds > 0 {
                                figure(analyticsDuration(insights.seconds, locale: locale))
                                if let change = insights.change {
                                    Text(change.formatted(.percent.precision(.fractionLength(0))
                                        .sign(strategy: .always(includingZero: false)).locale(locale)))
                                        .foregroundStyle(palette.muted)
                                }
                            }
                            Spacer(minLength: 0)
                            HStack(spacing: 4) {
                                Text(number(insights.plays))
                                Text("analytics.plays")
                            }
                                .font(.subheadline)
                                .foregroundStyle(palette.muted)
                                .accessibilityElement(children: .combine)
                        }
                        HomeAnalyticsTimeline(points: insights.activity, kind: .listening, range: loadedFilter.range,
                                              emptyMessage: insights.seconds > 0 ? nil : "analytics.no_listening_data")
                    }
                    .layoutPriority(1)
                    HomeAnalyticsCard("analytics.streak", icon: "flame.fill") {
                        VStack(alignment: .leading, spacing: 6) {
                            figure(number(insights.streak))
                            Text("analytics.days").foregroundStyle(palette.muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 115, maxHeight: .infinity, alignment: .leading)
                        .background(alignment: .trailing) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 84))
                                .foregroundStyle(palette.warning.opacity(0.13))
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(width: trailingCardWidth)
                }
                adaptiveRow(minimumWidth: minimumRowWidth) {
                    HomeAnalyticsCard("analytics.genre_distribution", icon: "music.note.list") {
                        let slices = insights.genres.enumerated().compactMap { index, genre -> HomeAnalyticsSlice? in
                            guard genre.seconds > 0 else { return nil }
                            return .init(id: genre.id.map { "genre-\($0)" } ?? "other",
                                         title: genre.id == nil ? localized("analytics.genre_other") : genre.name,
                                         value: genre.seconds, color: HomeAnalyticsSlice.colors[index])
                        }
                        donut(slices, empty: "analytics.no_genres", duration: true)
                    }
                    HomeAnalyticsCard("analytics.playback_outcomes", icon: "music.note") {
                        donut(outcomeSlices(insights.outcomes), empty: "analytics.no_playback_outcomes")
                    }
                    HomeAnalyticsCard("analytics.average_session", icon: "timer") {
                        VStack(alignment: .leading, spacing: 14) {
                            figure(insights.averageSessionSeconds.map { analyticsDuration($0, locale: locale) } ?? "—")
                            Text("analytics.per_playback_attempt").foregroundStyle(palette.muted)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                    .frame(width: trailingCardWidth)
                }
                topArtists(insights.topArtists)
                topTracks(insights.topTracks)
            }
        }
    }

    private func outcomeSlices(_ counts: [PlaybackEndReason: Int]) -> [HomeAnalyticsSlice] {
        let outcomes: [(PlaybackEndReason, Color)] = [
            (.completed, palette.online), (.skipped, palette.warning), (.stopped, palette.muted)
        ]
        let slices = outcomes.map { outcome, color -> HomeAnalyticsSlice in
            let title = localized("analytics.outcome_\(outcome.rawValue)")
            return HomeAnalyticsSlice(id: outcome.rawValue, title: title, value: counts[outcome, default: 0], color: color)
        }
        return slices.sorted { $0.value == $1.value ? $0.id < $1.id : $0.value > $1.value }
    }

    private var deviceSelection: Binding<ListeningSource> {
        Binding(get: { source }, set: { selection in
            if case .device(let id) = selection, !devices.contains(where: { $0.id == id }) {
                source = .all
            } else {
                source = selection
            }
        })
    }

    @ViewBuilder
    private func sectionResult<Filter: Equatable, Value, Content: View>(
        _ load: HomeInsightsLoad<Filter, Value>, filter: Filter, retry: @escaping () -> Void,
        @ViewBuilder content: (Value, Filter) -> Content
    ) -> some View {
        if load.hasFailed(for: filter) {
            HStack {
                Label("analytics.error", systemImage: "exclamationmark.circle").foregroundStyle(palette.muted)
                Button("analytics.retry", action: retry)
            }
        }
        if let snapshot = load.snapshot {
            content(snapshot.value, snapshot.filter)
        } else if !load.hasFailed(for: filter) {
            ProgressView()
                .accessibilityLabel(Text("storage.loading"))
                .frame(maxWidth: .infinity, minHeight: 140)
        }
    }

    private func topArtists(_ artists: [ListeningInsights.Artist]) -> some View {
        Group {
            if artists.isEmpty {
                HomeAnalyticsCard("analytics.top_artists", icon: "person.2") {
                    placeholder("analytics.no_top_artists")
                }
            } else {
                PagedCarousel(title: "analytics.top_artists", symbol: "person.2", items: artists,
                              width: max(0, width - 36), rows: 1, minimumCardWidth: 126,
                              cardHeight: { $0 + 42 }, iconStyle: .card) { artist in
                    HomeAnalyticsArtistCard(artist: artist, library: library) { open(.artist(artist.id, artist.name)) }
                }
                .padding(18)
                .homeAnalyticsSurface(palette)
            }
        }
    }

    private func topTracks(_ ranking: [ListeningInsights.RankedTrack]) -> some View {
        let visible = Array(ranking.prefix(expanded ? ranking.count : 5))
        return HomeAnalyticsCard("analytics.top_tracks", icon: "music.note.list", edgeToEdge: !visible.isEmpty) {
            if visible.isEmpty {
                placeholder("analytics.no_top_tracks")
            } else {
                TrackTable(tracks: visible.map(\.track), model: player, library: library, compact: false,
                           options: $trackOptions, isQueue: false, playlists: playlists,
                           listeningMetrics: Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) }), open: open)
                    .frame(height: LibraryTableStyle.headerHeight + LibraryTableStyle.rowHeight * CGFloat(visible.count))
            }
        } trailing: {
            if ranking.count > 5 {
                Button {
                    expanded.toggle()
                } label: {
                    Label(expanded ? "analytics.show_less" : "analytics.show_more",
                          systemImage: expanded ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.text)
                .accessibilityIdentifier("home.analytics.expandTracks")
            }
        }
        .clipShape(analyticsCardShape)
    }

    private func periodTabs(_ range: Binding<ListeningRange>, label: LocalizedStringKey) -> some View {
        AppTabSwitcher(selection: range, options: ListeningRange.allCases, label: label) { range in
            switch range {
            case .sevenDays: localized("analytics.range_7d")
            case .thirtyDays: localized("analytics.range_30d")
            case .all: localized("analytics.range_all")
            }
        }
    }

    private func sectionHeader<Controls: View>(_ title: LocalizedStringKey, @ViewBuilder controls: () -> Controls) -> some View {
        let heading = Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
        let controls = controls()
        return ViewThatFits(in: .horizontal) {
            HStack {
                heading.fixedSize()
                Spacer(minLength: 12)
                controls.fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                heading
                controls
            }
        }
    }

    private func adaptiveRow<Content: View>(minimumWidth: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        let layout = width >= minimumWidth
            ? AnyLayout(HStackLayout(alignment: .top, spacing: cardSpacing))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: cardSpacing))
        return layout { content() }
            .fixedSize(horizontal: false, vertical: true)
    }

    private func metric(_ title: LocalizedStringKey, icon: String, value: String) -> some View {
        HomeAnalyticsCard(title, icon: icon) { figure(value) }
    }

    private func figure(_ value: String) -> some View {
        Text(verbatim: value)
            .font(.title.bold())
            .monospacedDigit()
    }

    private func placeholder(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.callout)
            .foregroundStyle(palette.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 115)
    }

    @ViewBuilder private func donut(_ slices: [HomeAnalyticsSlice], empty: LocalizedStringKey, duration: Bool = false) -> some View {
        if !slices.contains(where: { $0.value > 0 }) {
            placeholder(empty)
        } else {
            HomeAnalyticsDonut(slices: slices, duration: duration)
        }
    }

    private func number(_ value: Int) -> String { value.formatted(.number.locale(locale)) }
    private func localized(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), locale: locale)
    }
}

struct HomeAnalyticsCard<Content: View, Trailing: View>: View {
    @Environment(\.themePalette) private var palette
    let title: LocalizedStringKey
    let icon: String
    let edgeToEdge: Bool
    @ViewBuilder let content: () -> Content
    @ViewBuilder let trailing: () -> Trailing

    init(_ title: LocalizedStringKey, icon: String, edgeToEdge: Bool = false, @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.icon = icon
        self.edgeToEdge = edgeToEdge
        self.content = content
        self.trailing = trailing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: edgeToEdge ? 0 : 14) {
            HStack {
                CardHeading(title: title, symbol: icon)
                Spacer(minLength: 8)
                trailing()
            }
            .padding(edgeToEdge ? 18 : 0)
            content()
        }
        .padding(edgeToEdge ? 0 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .homeAnalyticsSurface(palette)
    }
}

private extension View {
    func homeAnalyticsSurface(_ palette: ThemePalette) -> some View {
        background(palette.surface, in: analyticsCardShape)
            .overlay { analyticsCardShape.strokeBorder(palette.separator).allowsHitTesting(false) }
    }
}

private struct HomeAnalyticsArtistCard: View {
    let artist: ListeningInsights.Artist
    let library: LibraryService
    let open: () -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var artwork: CGImage?

    var body: some View {
        Button(action: open) {
            VStack(spacing: 5) {
                GeometryReader { proxy in
                    let diameter = min(proxy.size.width, proxy.size.height, 126)
                    DetailArtworkTile(artwork: artwork, placeholder: LibraryEntityKind.artists.symbol, size: diameter)
                        .detailArtworkFrame(cornerRadius: diameter / 2, palette: palette)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityHidden(true)
                }
                Text(verbatim: artist.name).font(.callout.weight(.medium)).lineLimit(1)
                Text(verbatim: analyticsDuration(artist.seconds, locale: locale))
                    .font(.caption).foregroundStyle(palette.muted)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: artist.artworkKey) {
            artwork = nil
            guard !artist.artworkKey.isEmpty, let data = try? await library.artwork(for: artist.artworkKey, size: .medium),
                  !Task.isCancelled, let decoded = await LibraryCellArtwork.decode(data), !Task.isCancelled else { return }
            artwork = decoded
        }
    }
}
