import OSLog
import SwiftUI

struct InsightView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(SyncModel.self) private var sync: SyncModel?
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    @State private var libraryPeriod = InsightPeriod.week
    @State private var listeningPeriod = InsightPeriod.week
    @State private var source = InsightSource.all
    @State private var now = Date()
    @State private var library: LibraryInsight?
    @State private var listening: ListeningInsight?
    @State private var libraryFailed = false
    @State private var listeningFailed = false
    @State private var libraryRetry = 0
    @State private var listeningRetry = 0

    private enum Load: Hashable {
        case library(InsightPeriod, Date, Int?, Int?, Int)
        case listening(InsightPeriod, InsightSource, Date, String?, Int?, Int?, Int?, Int)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                sectionHeader("insight_library_section") {
                    periodMenu($libraryPeriod, label: "insight_library_period")
                }
                if libraryFailed || sync?.storageUnavailable == true {
                    failure(retry: { libraryRetry += 1 })
                } else if let library {
                    librarySection(library)
                } else {
                    loading
                }

                sectionHeader("insight_listening_section") {
                    sourceMenu
                    periodMenu($listeningPeriod, label: "insight_listening_period")
                }
                .padding(.top, 12)
                if listeningFailed || sync?.storageUnavailable == true {
                    failure(retry: { listeningRetry += 1 })
                } else if let listening {
                    listeningSection(listening)
                } else {
                    loading
                }
            }
            .padding(20)
        }
        .background(colors.background)
        .rootTabHeader(.insight)
        .navigationDestination(for: LibraryTrackArtist.self) { artist in
            LibraryEntityDetailView(kind: .artists, entityID: artist.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = Date() }
        }
        .task(id: Load.library(libraryPeriod, Calendar.current.startOfDay(for: now),
                               sync?.libraryRevision, sync?.playlistRevision, libraryRetry)) {
            guard sync?.storageUnavailable != true else { return }
            libraryFailed = false
            do {
                let update = try await sync?.libraryInsight(libraryPeriod, now: now) ?? LibraryInsight()
                try Task.checkCancellation()
                library = update
            } catch {
                guard !Task.isCancelled else { return }
                libraryFailed = true
                Log.sync.error("Unable to load library Insight: \(String(describing: error))")
            }
        }
        .task(id: Load.listening(listeningPeriod, source, Calendar.current.startOfDay(for: now), sync?.desktop?.desktopId,
                                 sync?.libraryRevision, sync?.listeningRevision, playback?.listeningRevision, listeningRetry)) {
            guard sync?.storageUnavailable != true else { return }
            listeningFailed = false
            do {
                let update = try await sync?.listeningInsight(listeningPeriod, source: source, now: now) ?? ListeningInsight()
                try Task.checkCancellation()
                listening = update
                source = update.effectiveSource
            } catch {
                guard !Task.isCancelled else { return }
                listeningFailed = true
                Log.sync.error("Unable to load listening Insight: \(String(describing: error))")
            }
        }
        .accessibilityIdentifier("screen.insight")
    }

    private func librarySection(_ data: LibraryInsight) -> some View {
        let slices = data.quality.enumerated().map { index, item in
            let (title, color) = qualityStyle(item.tier)
            return InsightDonut.Slice(id: index, title: title, value: item.count, color: color)
        }
        return VStack(spacing: 12) {
            metric("insight_library_size", data.bytes.formatted(.byteCount(style: .file).locale(locale)))
            pair {
                metric("insight_total_tracks", number(data.tracks))
            } second: {
                metric("insight_total_albums", number(data.albums))
            }
            pair {
                metric("insight_total_artists", number(data.artists))
            } second: {
                metric("insight_total_playlists", number(data.playlists))
            }
            pair(wideOnly: true) {
                InsightCard("insight_library_growth", symbol: "chart.xyaxis.line") {
                    if data.tracks > 0 && !data.growth.isEmpty {
                        InsightTimeline(points: data.growth, interval: libraryPeriod == .all ? .year : .day)
                    } else {
                        empty("insight_no_library_data")
                    }
                }
            } second: {
                InsightCard("insight_audio_quality", symbol: "waveform") {
                    if slices.isEmpty {
                        empty("insight_no_audio_quality")
                    } else {
                        InsightDonut(slices: slices, summary: Text(number(data.tracks)))
                    }
                }
            }
        }
    }

    private func listeningSection(_ data: ListeningInsight) -> some View {
        let genreColors: [Color] = [.blue, .purple, .teal, .orange, .pink, colors.textMuted]
        let genres = data.genres.enumerated().map { index, genre in
            InsightDonut.Slice(id: index, title: genre.name.map { Text(verbatim: $0) } ?? Text("insight_other"),
                               value: genre.seconds, color: genreColors[index])
        }
        let outcomes = [
            InsightDonut.Slice(id: 0, title: Text("insight_completed"), value: data.completed, color: colors.primary),
            InsightDonut.Slice(id: 1, title: Text("insight_skipped"), value: data.skipped, color: colors.qualityHiRes),
            InsightDonut.Slice(id: 2, title: Text("insight_stopped"), value: data.stopped, color: colors.textMuted)
        ].sorted { $0.value > $1.value }
        let attempts = data.completed + data.skipped + data.stopped

        return VStack(spacing: 12) {
            InsightCard("insight_total_time", symbol: "headphones") {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .lastTextBaseline) {
                        listeningTotal(data)
                        Spacer()
                        Text("\(data.plays) plays").font(.subheadline).foregroundStyle(colors.textMuted)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        listeningTotal(data)
                        Text("\(data.plays) plays").font(.subheadline).foregroundStyle(colors.textMuted)
                    }
                }
                if data.seconds > 0 {
                    InsightTimeline(points: data.activity, interval: listeningPeriod == .all ? .month : .day,
                                    isListening: true)
                } else {
                    empty("insight_no_listening_data")
                }
            }
            pair {
                metric("insight_streak", String(localized: "\(data.streak) days", locale: locale))
            } second: {
                metric("insight_average_session", insightDuration(data.averageSession, locale: locale))
            }
            pair(wideOnly: true) {
                InsightCard("insight_genre_distribution", symbol: "tag") {
                    if genres.isEmpty {
                        empty("insight_no_genres")
                    } else {
                        InsightDonut(slices: genres,
                                     summary: Text(insightDuration(genres.reduce(0) { $0 + $1.value }, locale: locale)),
                                     isDuration: true)
                    }
                }
            } second: {
                InsightCard("insight_playback_outcomes", symbol: "music.note") {
                    if attempts == 0 {
                        empty("insight_no_outcomes")
                    } else {
                        InsightDonut(slices: outcomes, summary: Text("\(attempts) attempts"))
                    }
                }
            }
            InsightCard("insight_top_artists", symbol: "person.2") {
                if data.artists.isEmpty {
                    empty("insight_no_top_artists")
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(data.artists) { artist in
                                NavigationLink(value: LibraryTrackArtist(id: artist.id, name: artist.name)) {
                                    DiscCard(title: artist.name, subtitle: insightDuration(artist.seconds, locale: locale),
                                             artworkURL: artist.artworkURL, placeholderSymbol: "person.fill", isCircular: true)
                                        .frame(width: 112)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .contentMargins(.horizontal, InsightSurface.inset, for: .scrollContent)
                    .scrollIndicators(.hidden)
                    .padding(.horizontal, -InsightSurface.inset)
                }
            }
            InsightTopTracks(tracks: data.tracks)
        }
    }

    private func listeningTotal(_ data: ListeningInsight) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(insightDuration(data.seconds, locale: locale))
                .font(.largeTitle.bold())
                .foregroundStyle(colors.textMain)
            if let change = data.change {
                let percent = change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()).locale(locale))
                Text("\(percent) from previous period")
                    .font(.caption)
                    .foregroundStyle(colors.textMuted)
            }
        }
    }

    private func sectionHeader<Controls: View>(_ title: LocalizedStringKey, @ViewBuilder controls: () -> Controls) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                sectionTitle(title)
                Spacer()
                controls()
            }
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle(title)
                HStack { controls() }
            }
        }
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.title2.bold()).foregroundStyle(colors.textMain)
            .accessibilityAddTraits(.isHeader)
    }

    private func periodMenu(_ selection: Binding<InsightPeriod>, label: LocalizedStringKey) -> some View {
        Menu {
            Picker(selection: selection) {
                ForEach(InsightPeriod.allCases, id: \.self) { period in
                    Text(period.title).tag(period)
                }
            } label: {
                Text(label)
            }
            .pickerStyle(.inline)
        } label: {
            selectionLabel(Text(selection.wrappedValue.title))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(selection.wrappedValue.title))
    }

    private var sourceMenu: some View {
        let options: [InsightSource] = [.all, .device]
            + (sync?.desktop == nil ? [] : [.desktop])
            + (listening?.hasOtherDevices == true ? [.other] : [])
        return Menu {
            Picker("insight_source", selection: $source) {
                ForEach(options, id: \.self) { option in sourceTitle(option).tag(option) }
            }
            .pickerStyle(.inline)
        } label: {
            selectionLabel(sourceTitle(source))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        .accessibilityLabel(Text("insight_source"))
        .accessibilityValue(sourceTitle(source))
    }

    private func selectionLabel(_ title: Text) -> some View {
        HStack(spacing: 8) {
            title.multilineTextAlignment(.leading)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
        }
        .font(.body)
        .foregroundStyle(colors.textMuted)
        .padding(.horizontal, 8)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
    }

    private func sourceTitle(_ option: InsightSource) -> Text {
        switch option {
        case .all: Text("insight_all_devices")
        case .device: Text("insight_this_device")
        case .desktop: sync?.desktop.map { Text(verbatim: $0.displayName) } ?? Text("insight_desktop")
        case .other: Text("insight_other_devices")
        }
    }

    private func metric(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(colors.textMuted)
            Text(value).font(.title2.bold()).foregroundStyle(colors.textMain)
        }
        .accessibilityElement(children: .combine)
        .modifier(InsightSurface())
    }

    private func pair<First: View, Second: View>(
        wideOnly: Bool = false, @ViewBuilder first: () -> First, @ViewBuilder second: () -> Second
    ) -> some View {
        let horizontal = !typeSize.isAccessibilitySize && (!wideOnly || sizeClass == .regular)
        let layout = horizontal ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                                : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            first()
            second()
        }
    }

    private func qualityStyle(_ tier: PlaybackItem.AudioQuality.Tier?) -> (Text, Color) {
        switch tier {
        case .lossy: (Text("track_info_quality_lossy"), colors.textMuted)
        case .lossless: (Text("track_info_quality_lossless"), colors.primary)
        case .hiRes: (Text("track_info_quality_hi_res"), colors.qualityHiRes)
        case .dsd: (Text("track_info_quality_dsd"), colors.qualityDsd)
        case nil: (Text("insight_unknown_quality"), colors.sliderInactive)
        }
    }

    private func number(_ count: Int) -> String { count.formatted(.number.locale(locale)) }

    private func empty(_ message: LocalizedStringKey) -> some View {
        Text(message).font(.subheadline).foregroundStyle(colors.textMuted).padding(.vertical, 20)
    }

    private var loading: some View {
        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
    }

    private func failure(retry: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label("insight_load_error", systemImage: "exclamationmark.triangle")
        } actions: {
            if sync?.storageUnavailable != true { Button("lyrics_plugins_retry", action: retry) }
        }
    }
}

private extension InsightPeriod {
    var title: LocalizedStringKey {
        switch self {
        case .week: "insight_range_7d"
        case .month: "insight_range_30d"
        case .all: "insight_range_all"
        }
    }
}

struct InsightCard<Content: View>: View {
    @Environment(\.airmedyColors) private var colors
    let title: LocalizedStringKey
    let symbol: String
    @ViewBuilder let content: () -> Content

    init(_ title: LocalizedStringKey, symbol: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(colors.textMain)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .modifier(InsightSurface())
    }
}

private struct InsightSurface: ViewModifier {
    @Environment(\.airmedyColors) private var colors

    static let inset: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.inset)
            .background(colors.card, in: .rect(cornerRadius: 20))
    }
}

#Preview("Empty Insight") {
    NavigationStack {
        InsightView()
    }
    .airmedyTheme(.system)
}
