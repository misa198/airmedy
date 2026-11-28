import SwiftUI

extension EnvironmentValues {
    @Entry var compactPlaybackLyrics = false
    @Entry var stagesPlaybackLyrics = false
}

struct PlaybackLyricsView: View {
    @Environment(\.themePalette) private var palette

    let content: LyricsPlaybackContent
    var credit: AttributedString? = nil
    let auxiliary: LyricsAuxiliaryTracks?
    let choices: LyricsAuxiliaryChoices
    let playback: PlaybackSnapshot
    let isVisible: Bool
    let onSeek: (Double, @escaping (PlaybackSnapshot?) -> Void) -> Void

    var body: some View {
        switch content {
        case .plain(let text):
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: text)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.text.opacity(0.8))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LyricsCreditRow(credit: credit, size: 12, inactiveOpacity: 0.8)
                }
            }
            .accessibilityIdentifier("lyrics.plain")
        case .timed(let timeline):
            TimedLyricsView(timeline: timeline, credit: credit, auxiliary: auxiliary, choices: choices, playback: playback,
                            isVisible: isVisible, onSeek: onSeek)
        }
    }
}

private struct TimedLyricsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.compactPlaybackLyrics) private var compact
    @Environment(\.stagesPlaybackLyrics) private var staging
    @State private var followState = LyricsFollowState.following
    @State private var scrollPhase = ScrollPhase.idle
    @State private var hoveredGroup: Int?
    @State private var visibleRows: Set<LyricsTimeline.Row> = []
    @State private var lineSeek: LyricsLineSeek?
    @State private var clock = LyricsPresentationClock()

    let timeline: LyricsTimeline
    let credit: AttributedString?
    let auxiliary: LyricsAuxiliaryTracks?
    let choices: LyricsAuxiliaryChoices
    let playback: PlaybackSnapshot
    let isVisible: Bool
    let onSeek: (Double, @escaping (PlaybackSnapshot?) -> Void) -> Void

    private var isBrowsing: Bool {
        followState == .browsing
    }

    private var resumeFollowing: Bool {
        isVisible && isBrowsing && scrollPhase == .idle
    }

    private func lyricsMotion(duration: Double) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: duration)
    }

    var body: some View {
        GeometryReader { viewport in
            let height = viewport.size.height
            let followOffset: CGFloat = compact ? 64 : 112
            let topScrollSpace = min(followOffset, height / 2)
            let followAnchor = UnitPoint(x: 0, y: topScrollSpace / max(1, height))
            ScrollViewReader { reader in
                // Word sweeps follow the display refresh rate; line-synced rows only change at line boundaries.
                TimelineView(.animation(minimumInterval: timeline.hasWordTiming ? nil : 1.0 / 30,
                                        paused: !isVisible || playback.state != .playing)) { _ in
                    let milliseconds = clock.milliseconds(for: playback.lyricsPosition(at: .now) * 1_000)
                    let frame = timeline.frame(at: milliseconds)
                    let canFollow = lineSeek?.canFollow(frame.focus, sampledAt: playback.positionSampledAt) ?? true
                    let target = isVisible && !isBrowsing && canFollow ? frame.focus : nil
                    ScrollView {
                        LazyVStack(spacing: compact ? 6 : 8) {
                            ForEach(timeline.rows, id: \.self) { row in
                                switch row {
                                case .group(let index):
                                    group(at: index, highlighted: frame.highlighted.contains(index), time: milliseconds,
                                          followAnchor: followAnchor) { anchor in
                                        seek(to: index)
                                        withAnimation(lyricsMotion(duration: 0.3)) {
                                            reader.scrollTo(LyricsTimeline.Row.group(index), anchor: anchor)
                                        }
                                    }
                                case .interlude(let gap):
                                    interlude(gap, at: milliseconds)
                                }
                            }
                            if let credit {
                                LyricsCreditRow(credit: credit, size: compact ? 14 : 19.0 * 96 / 72 * 1.08 * 0.7,
                                                isBrowsing: isBrowsing)
                                    .padding(.vertical, 9)
                            }
                        }
                        // Give the first and last rows enough room to reach the follow anchor.
                        .scrollTargetLayout()
                        .padding(.top, topScrollSpace)
                        .padding(.bottom, height - topScrollSpace)
                    }
                    .accessibilityIdentifier("lyrics.timed")
                    .task(id: staging ? target : nil) {
                        guard staging, let target else { return }
                        // Let the opening viewport lay out its scroll targets before positioning it.
                        do {
                            try await Task.sleep(for: .milliseconds(16))
                            try Task.checkCancellation()
                            reader.scrollTo(target, anchor: followAnchor)
                        } catch { }
                    }
                    .onScrollTargetVisibilityChange(idType: LyricsTimeline.Row.self, threshold: 0.01) { rows in
                        visibleRows = Set(rows)
                    }
                    .onScrollPhaseChange { _, phase in
                        scrollPhase = phase
                        if phase == .interacting || phase == .decelerating {
                            followState = .browsing
                            lineSeek = nil
                        }
                    }
                    .onChange(of: target, initial: true) { previous, current in
                        guard let current else { return }
                        lineSeek = nil
                        let animate = !staging && followState.animatesScroll(from: previous, to: current, visibleRows: visibleRows)
                        followState = .following
                        withAnimation(animate ? lyricsMotion(duration: 0.3) : nil) {
                            reader.scrollTo(current, anchor: followAnchor)
                        }
                    }
                    .onChange(of: choices) {
                        if let target { reader.scrollTo(target, anchor: followAnchor) }
                    }
                }
            }
        }
        .task(id: resumeFollowing) {
            guard resumeFollowing else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                try Task.checkCancellation()
                followState = .resuming
            } catch {
                // A new scroll interaction or hiding the surface cancels the countdown.
            }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                followState = .following
                scrollPhase = .idle
                lineSeek = nil
            }
        }
    }

    private func seek(to index: Int) {
        let request = LyricsLineSeek()
        lineSeek = request
        followState = .following
        onSeek(Double(timeline.groups[index].seekTime) / 1_000) { snapshot in
            guard lineSeek?.id == request.id else { return }
            guard let snapshot else {
                lineSeek = nil
                return
            }
            // Overlapping vocals can have a different playback focus at the seek position.
            let focus = timeline.frame(at: snapshot.position * 1_000).focus
            lineSeek?.acknowledgement = (snapshot.positionSampledAt, focus)
        }
    }

    private func group(at index: Int, highlighted: Bool, time: Double, followAnchor: UnitPoint,
                       seek: @escaping (UnitPoint) -> Void) -> some View {
        let group = timeline.groups[index]
        return DrawerLyricGroupRow(
            index: index, group: group, auxiliary: auxiliary?.lines[index], choices: choices,
            highlighted: highlighted, hasWordTiming: timeline.hasWordTiming, isBrowsing: isBrowsing,
            time: group.renderTime(at: time), inactiveOpacity: hoveredGroup == index ? 0.5 : 0.4,
            followAnchor: followAnchor, animation: lyricsMotion(duration: 0.3), seek: seek
        ) { hovering in
            if hovering { hoveredGroup = index }
            else if hoveredGroup == index { hoveredGroup = nil }
        }
        .equatable()
    }

    private func interlude(_ gap: LyricsTimeline.Interlude, at milliseconds: Double) -> some View {
        LyricsInterludeDots(gap: gap, milliseconds: gap.renderTime(at: milliseconds), isBrowsing: isBrowsing,
                            isDuet: timeline.groups[gap.nextGroupIndex].lines[0].isDuet)
            .animation(lyricsMotion(duration: 0.23), value: isBrowsing)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: timeline.groups[gap.nextGroupIndex].lines[0].isDuet ? .trailing : .leading)
    }
}

/// Skips re-rendering rows whose visible inputs did not change this frame.
private struct DrawerLyricGroupRow: View, Equatable {
    @Environment(\.compactPlaybackLyrics) private var compact

    let index: Int
    let group: LyricsTimeline.Group
    let auxiliary: [LyricsAuxiliaryTracks.Line]?
    let choices: LyricsAuxiliaryChoices
    let highlighted: Bool
    let hasWordTiming: Bool
    let isBrowsing: Bool
    let time: Double
    let inactiveOpacity: Double
    let followAnchor: UnitPoint
    let animation: Animation?
    let seek: (UnitPoint) -> Void
    let hover: (Bool) -> Void

    /// Group and auxiliary content are fixed by the index for one timeline identity.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.index == rhs.index && lhs.choices == rhs.choices && lhs.highlighted == rhs.highlighted
            && lhs.hasWordTiming == rhs.hasWordTiming && lhs.isBrowsing == rhs.isBrowsing && lhs.time == rhs.time
            && lhs.inactiveOpacity == rhs.inactiveOpacity && lhs.followAnchor == rhs.followAnchor
            && lhs.animation == rhs.animation
    }

    var body: some View {
        Button { seek(followAnchor) } label: {
            VStack(spacing: compact ? 3 : 4) {
                ForEach(group.lines.indices, id: \.self) { lineIndex in
                    PlaybackLyricLine(line: group.lines[lineIndex], auxiliary: auxiliary?[lineIndex],
                                      choices: choices, highlighted: highlighted, hasWordTiming: hasWordTiming,
                                      isBrowsing: isBrowsing, time: time, inactiveOpacity: inactiveOpacity)
                }
            }
            .padding(.vertical, compact ? 5 : 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: hover)
        .onKeyPress(.return) {
            seek(followAnchor)
            return .handled
        }
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityIdentifier("lyrics.line.\(index)")
    }
}

struct LyricsCreditRow: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let credit: AttributedString?
    let size: CGFloat
    var isBrowsing = false
    var immersive = false
    var inactiveOpacity = 0.4

    var body: some View {
        if let credit {
            let opacity = isBrowsing || (immersive && contrast != .increased)
                ? 1 : immersive ? 0.35 : hovering ? 0.5 : inactiveOpacity
            let animation: Animation? = reduceMotion ? nil
                : .timingCurve(0.4, 0, 0.2, 1, duration: immersive ? 0.32 : 0.23)
            Text("\(Text("lyrics.credit_prefix"))\(Text(credit))")
                .font(.system(size: size, weight: .regular))
                .lineSpacing(3)
                .tint(palette.text)
                .modifier(LyricEmphasis(foreground: palette.text, dimmed: palette.muted,
                                       increasedContrast: contrast == .increased, opacity: opacity))
                .animation(animation, value: isBrowsing)
                .animation(animation, value: opacity)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, immersive ? 8 : 0)
                .onHover { hovering = $0 }
                .accessibilityIdentifier("lyrics.credit")
        }
    }

    nonisolated static func parse(_ markdown: String) -> AttributedString? {
        let text = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Foundation loses image attributes inside links; strip inline images before parsing.
        let withoutImages = text.replacingOccurrences(
            of: #"(?<!\\)!\[(?:\\.|[^\]\\])*\]\((?:\\.|[^()\\]|\([^()]*\))*\)"#,
            with: "", options: .regularExpression)
        var credit = (try? AttributedString(markdown: withoutImages,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(withoutImages)
        let imageRanges = credit.runs.filter { $0.imageURL != nil }.map(\.range)
        for range in imageRanges.reversed() {
            credit.removeSubrange(range)
        }
        // Provider credits may open web pages, never local files or custom URL handlers.
        for run in credit.runs {
            if let link = run.link {
                if ["http", "https"].contains(link.scheme?.lowercased() ?? "") {
                    credit[run.range].underlineStyle = .single
                } else {
                    credit[run.range].link = nil
                }
            }
        }
        return String(credit.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : credit
    }
}
