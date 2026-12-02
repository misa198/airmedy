import SwiftUI

/// Synced lyrics that follow playback, ported from macOS `FullscreenTimedLyricsView`.
///
/// The focused row sits near the top. Scrolling switches to browsing, which shows every row at
/// full emphasis until three idle seconds pass. Tapping a row seeks to it. Follow scrolls move the
/// rows with a staggered spring instead of a single scroll animation.
struct TimedLyricsView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playerPanelStableHeight) private var stableHeight
    @State private var followState = LyricsFollowState.following
    @State private var scrollPhase = ScrollPhase.idle
    @State private var visibleRows: Set<TimedLyrics.Row> = []
    @State private var rowHeights: [TimedLyrics.Row: CGFloat] = [:]
    @State private var lineSeek: LyricsLineSeek?
    @State private var clock = LyricsPresentationClock()
    @State private var lineSprings = LyricsLineSpring()
    @State private var springReference: TimedLyrics.Row?

    let timeline: TimedLyrics
    let credit: AttributedString?
    let selection: LyricsAuxiliarySelection
    let playback: PlaybackModel
    let isVisible: Bool
    let glowEnabled: Bool
    let typography: LyricsTypography
    var preferredFollowOffset: CGFloat = 48
    var bottomInset: CGFloat = 0

    private var isBrowsing: Bool { followState == .browsing }
    private var resumeFollowing: Bool { isVisible && isBrowsing && scrollPhase == .idle }
    private var creditRow: TimedLyrics.Row { .group(timeline.groups.count) }

    private func lyricsMotion(duration: Double) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: duration)
    }

    var body: some View {
        GeometryReader { proxy in
            // Lay out at the player's height so the panel growing or shrinking, as when the
            // controls collapse, only reveals more rows and never moves or re-scrolls them.
            let viewport = LyricsViewport(height: Self.layoutHeight(panel: proxy.size.height, stable: stableHeight),
                                          preferredFollowOffset: preferredFollowOffset)
            // Only line-synced rows grow when active; word-timed rows, interludes and the credit
            // use the full width so the text hugs the edge it is aligned to.
            let scaleInset = timeline.hasWordTiming ? 0 : LyricsRowAppearance.scaleInset(for: proxy.size.width)
            ScrollViewReader { reader in
                // Follow the display refresh rate; only the active row and moving offsets change per frame.
                TimelineView(.animation(paused: !isVisible || (!playback.snapshot.isPlaying && lineSprings.endTime == nil))) { context in
                    let motionTime = context.date.timeIntervalSinceReferenceDate
                    let milliseconds = clock.milliseconds(for: playback.position(at: .now) * 1_000)
                    let frame = timeline.frame(at: milliseconds)
                    let canFollow = lineSeek?.canFollow(frame.focus, at: .now) ?? true
                    let target = !isBrowsing && canFollow ? frame.focus : nil
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(timeline.rows, id: \.self) { row in
                                Group {
                                    switch row {
                                    case .group(let index):
                                        group(at: index, frame: frame, time: milliseconds, scaleInset: scaleInset) {
                                            seek(to: index, from: frame.focus)
                                            scroll(to: row, animated: true, reader: reader,
                                                   anchor: viewport.followAnchor(rowHeight: rowHeights[row] ?? 0))
                                        }
                                    case .interlude(let nextGroupIndex):
                                        if let gap = timeline.interludes[nextGroupIndex] {
                                            interlude(gap, row: row, focus: frame.focus, at: milliseconds)
                                        }
                                    }
                                }
                                .offset(y: lineSprings.offset(for: row, at: motionTime))
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                    guard rowHeights[row] != height else { return }
                                    rowHeights[row] = height
                                    if target == row {
                                        scroll(to: row, animated: false, reader: reader,
                                               anchor: viewport.followAnchor(rowHeight: height))
                                    }
                                }
                                .onDisappear { rowHeights[row] = nil }
                            }
                            if let credit {
                                let appearance = LyricsRowAppearance(row: creditRow, focus: frame.focus, highlighted: false,
                                                                     browsing: isBrowsing, enhanced: timeline.hasWordTiming)
                                LyricsRowEffects(opacity: contrast != .increased ? appearance.opacity : 1,
                                                 blur: contrast != .increased ? appearance.blur : 0,
                                                 scale: appearance.scale, scaleInset: 0) { _ in
                                    LyricsCreditText(credit: credit, size: typography.credit * 0.6)
                                        .padding(.vertical, 8)
                                }
                                .animation(lyricsMotion(duration: 0.32), value: appearance)
                                .offset(y: lineSprings.offset(for: creditRow, at: motionTime))
                            }
                        }
                        .scrollTargetLayout()
                        // Give the first and last rows enough room to reach the follow anchor.
                        .padding(.top, viewport.topInset)
                        .padding(.bottom, max(viewport.bottomInset, viewport.overscan + bottomInset))
                    }
                    .scrollIndicators(.never)
                    .frame(height: viewport.scrollHeight)
                    .offset(y: -viewport.overscan)
                    .frame(height: proxy.size.height, alignment: .top)
                    .accessibilityIdentifier("lyrics.timed")
                    .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { _, size in
                        guard size.height > 0, let target else { return }
                        scroll(to: target, animated: false, reader: reader,
                               anchor: viewport.followAnchor(rowHeight: rowHeights[target] ?? 0))
                    }
                    .onScrollGeometryChange(for: Double.self) { $0.contentOffset.y } action: { before, after in
                        // Offset rows by the distance the scroll actually moved, in the update that lands it.
                        guard !reduceMotion, let reference = springReference else { return }
                        springReference = nil
                        moveSprings(reference: reference, delta: after - before)
                    }
                    .onScrollTargetVisibilityChange(idType: TimedLyrics.Row.self, threshold: 0.01) { rows in
                        visibleRows = Set(rows)
                    }
                    .onScrollPhaseChange { _, phase in
                        scrollPhase = phase
                        if phase == .interacting || phase == .decelerating {
                            followState = .browsing
                            lineSeek = nil
                            stopSpring()
                        }
                    }
                    .onChange(of: target, initial: true) { previous, current in
                        guard let current else { return }
                        lineSeek = nil
                        let animate = isVisible && followState.animatesScroll(from: previous, to: current, visibleRows: visibleRows)
                        followState = .following
                        scroll(to: current, animated: animate, reader: reader,
                               anchor: viewport.followAnchor(rowHeight: rowHeights[current] ?? 0))
                    }
                    .onChange(of: selection) {
                        // Row heights change with the selected auxiliary text; keep the active row in its slot.
                        stopSpring()
                        if let target {
                            reader.scrollTo(target, anchor: viewport.followAnchor(rowHeight: rowHeights[target] ?? 0))
                        }
                    }
                }
            }
        }
        // Fade rows out at the edges instead of slicing them in half; the mask also clips.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: max(preferredFollowOffset - 8, 0))
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 96)
            }
        }
        .contentShape(Rectangle())
        .task(id: lineSprings.endTime) {
            guard let end = lineSprings.endTime else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, end - Date.now.timeIntervalSinceReferenceDate)))
                try Task.checkCancellation()
                lineSprings.stop()
            } catch {}
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { stopSpring() }
        }
        .onDisappear { stopSpring() }
        .task(id: resumeFollowing) {
            guard resumeFollowing else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                try Task.checkCancellation()
                followState = .resuming
            } catch {
                // A new scroll interaction or hiding the panel cancels the countdown.
            }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                stopSpring()
                followState = .following
                scrollPhase = .idle
                lineSeek = nil
            }
        }
    }

    static func layoutHeight(panel: CGFloat, stable: CGFloat) -> CGFloat {
        max(panel, stable)
    }

    private func stopSpring() {
        springReference = nil
        lineSprings.stop()
    }

    private func moveSprings(reference: TimedLyrics.Row, delta: Double) {
        lineSprings.move(rows: timeline.rows + (credit == nil ? [] : [creditRow]),
                         reference: reference, delta: delta, at: Date.now.timeIntervalSinceReferenceDate)
    }

    private func scroll(to row: TimedLyrics.Row, animated: Bool, reader: ScrollViewProxy, anchor: UnitPoint) {
        if !animated || reduceMotion {
            stopSpring()
        } else {
            springReference = row
        }
        reader.scrollTo(row, anchor: anchor)
    }

    private func seek(to index: Int, from focus: TimedLyrics.Row?) {
        lineSeek = LyricsLineSeek(fromFocus: focus, started: .now)
        followState = .following
        playback.seek(to: Double(timeline.groups[index].seekTime) / 1_000)
    }

    private func group(at index: Int, frame: TimedLyrics.Frame, time: Double, scaleInset: CGFloat,
                       seek: @escaping () -> Void) -> some View {
        let group = timeline.groups[index]
        let highlighted = frame.highlighted.contains(index)
        let glow = glowEnabled && !reduceMotion && contrast != .increased && !isBrowsing
        return LyricGroupRow(
            index: index, group: group, selection: selection,
            appearance: LyricsRowAppearance(row: .group(index), focus: frame.focus, highlighted: highlighted,
                                            browsing: isBrowsing, enhanced: timeline.hasWordTiming),
            highlighted: highlighted, hasWordTiming: timeline.hasWordTiming, isBrowsing: isBrowsing,
            time: group.renderTime(at: time, trailingDuration: glow && timeline.hasWordTiming ? 500 : 0),
            scaleInset: scaleInset, glowEnabled: glow, typography: typography,
            animation: lyricsMotion(duration: 0.32), seek: seek
        )
        .equatable()
    }

    private func interlude(_ gap: TimedLyrics.Interlude, row: TimedLyrics.Row, focus: TimedLyrics.Row?,
                           at milliseconds: Double) -> some View {
        let dotSize = typography.main * 0.33
        let isDuet = timeline.groups[gap.nextGroupIndex].lines.first?.isDuet ?? false
        let appearance = LyricsRowAppearance(row: row, focus: focus, highlighted: focus == row,
                                             browsing: isBrowsing, enhanced: true)
        return LyricsRowEffects(opacity: contrast != .increased ? appearance.opacity : 1,
                                blur: contrast != .increased ? appearance.blur : 0,
                                scale: 1, scaleInset: 0, trailing: isDuet) { rowOpacity in
            LyricsInterludeDots(gap: gap, milliseconds: gap.renderTime(at: milliseconds), isBrowsing: isBrowsing,
                                isDuet: isDuet, dotSize: dotSize, rowOpacity: rowOpacity)
                .frame(maxWidth: .infinity, alignment: isDuet ? .trailing : .leading)
        }
        .animation(lyricsMotion(duration: 0.32), value: appearance)
        .animation(lyricsMotion(duration: 0.32), value: isBrowsing)
        .padding(.vertical, dotSize)
    }
}

/// Skips redrawing karaoke text and blur for rows whose visible inputs did not change this frame.
private struct LyricGroupRow: View, Equatable {
    @Environment(\.colorSchemeContrast) private var contrast

    let index: Int
    let group: TimedLyrics.Group
    let selection: LyricsAuxiliarySelection
    let appearance: LyricsRowAppearance
    let highlighted: Bool
    let hasWordTiming: Bool
    let isBrowsing: Bool
    let time: Double
    let scaleInset: CGFloat
    let glowEnabled: Bool
    let typography: LyricsTypography
    let animation: Animation?
    let seek: () -> Void

    /// Group content is fixed by the index for one timeline identity.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.index == rhs.index && lhs.selection == rhs.selection && lhs.appearance == rhs.appearance
            && lhs.highlighted == rhs.highlighted && lhs.hasWordTiming == rhs.hasWordTiming
            && lhs.isBrowsing == rhs.isBrowsing && lhs.time == rhs.time && lhs.scaleInset == rhs.scaleInset
            && lhs.animation == rhs.animation && lhs.glowEnabled == rhs.glowEnabled && lhs.typography == rhs.typography
    }

    var body: some View {
        Button(action: seek) {
            LyricsRowEffects(opacity: contrast != .increased ? appearance.opacity : 1,
                             blur: contrast != .increased ? appearance.blur : 0,
                             scale: appearance.scale, scaleInset: scaleInset,
                             // Reserve the growth on the side away from the text, as Android does.
                             trailing: group.lines.first?.isDuet ?? false) { rowOpacity in
                VStack(spacing: 4) {
                    ForEach(group.lines.indices, id: \.self) { lineIndex in
                        PlaybackLyricLine(line: group.lines[lineIndex], selection: selection, highlighted: highlighted,
                                          hasWordTiming: hasWordTiming, isBrowsing: isBrowsing, time: time,
                                          inactiveOpacity: 0.35, rowOpacity: rowOpacity, glowEnabled: glowEnabled,
                                          typography: typography)
                    }
                }
            }
            .animation(animation, value: appearance)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityIdentifier("lyrics.line.\(index)")
    }
}
