import SwiftUI

struct FullscreenLyricsView: View {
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
                VStack(alignment: .leading, spacing: 24) {
                    Text(verbatim: text)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(palette.text.opacity(0.7))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LyricsCreditRow(credit: credit, size: 16, inactiveOpacity: 0.7)
                }
            }
            .accessibilityIdentifier("lyrics.plain")
        case .timed(let timeline):
            FullscreenTimedLyricsView(timeline: timeline, credit: credit, auxiliary: auxiliary, choices: choices, playback: playback,
                                      isVisible: isVisible, onSeek: onSeek)
        }
    }
}

private struct FullscreenTimedLyricsView: View {
    @Environment(AppearanceState.self) private var appearance
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var followState = LyricsFollowState.following
    @State private var scrollPhase = ScrollPhase.idle
    @State private var visibleRows: Set<LyricsTimeline.Row> = []
    @State private var rowHeights: [LyricsTimeline.Row: CGFloat] = [:]
    @State private var lineSeek: LyricsLineSeek?
    @State private var clock = LyricsPresentationClock()
    @State private var lineSprings = LyricsLineSpring()
    @State private var springReference: LyricsTimeline.Row?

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
            let scrollViewport = FullscreenLyricsViewport(height: viewport.size.height)
            let scaleInset = FullscreenLyricAppearance.scaleInset(for: viewport.size.width)
            ScrollViewReader { reader in
                // Follow the display refresh rate; only the active row and moving offsets change per frame.
                TimelineView(.animation(paused: !isVisible || (playback.state != .playing && lineSprings.endTime == nil))) { context in
                    // Sample motion at the frame's timestamp, not whenever the body happens to be evaluated.
                    let motionTime = context.date.timeIntervalSinceReferenceDate
                    let milliseconds = clock.milliseconds(for: playback.lyricsPosition(at: .now) * 1_000)
                    let frame = timeline.frame(at: milliseconds)
                    let canFollow = lineSeek?.canFollow(frame.focus, sampledAt: playback.positionSampledAt) ?? true
                    let target = !isBrowsing && canFollow ? frame.focus : nil
                    ScrollView {
                        LazyVStack(spacing: 24) {
                            ForEach(timeline.rows, id: \.self) { row in
                                Group {
                                    switch row {
                                    case .group(let index):
                                        group(at: index, highlighted: frame.highlighted.contains(index), focus: frame.focus,
                                              time: milliseconds, followAnchor: scrollViewport.followAnchor(rowHeight: rowHeights[row] ?? 0),
                                              scaleInset: scaleInset) { anchor in
                                            seek(to: index)
                                            scroll(to: .group(index), animated: true, reader: reader, anchor: anchor)
                                        }
                                    case .interlude(let gap):
                                        interlude(gap, focus: frame.focus, at: milliseconds, scaleInset: scaleInset)
                                    }
                                }
                                .offset(y: lineSprings.offset(for: row, at: motionTime))
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                    guard rowHeights[row] != height else { return }
                                    rowHeights[row] = height
                                    if target == row {
                                        scroll(to: row, animated: false, reader: reader,
                                               anchor: scrollViewport.followAnchor(rowHeight: height))
                                    }
                                }
                                .onDisappear { rowHeights[row] = nil }
                            }
                            if let credit {
                                let row = LyricsTimeline.Row.group(timeline.groups.count)
                                let appearance = FullscreenLyricAppearance(
                                    row: row, focus: frame.focus, highlighted: false,
                                    browsing: isBrowsing, enhanced: timeline.hasWordTiming)
                                LyricsRowEffects(opacity: contrast != .increased ? appearance.opacity : 1,
                                                 blur: contrast != .increased ? appearance.blur : 0,
                                                 scale: appearance.scale,
                                                 scaleInset: scaleInset) { _ in
                                    LyricsCreditRow(credit: credit, size: 40 * 0.7, isBrowsing: isBrowsing, immersive: true)
                                }
                                .animation(lyricsMotion(duration: 0.32), value: appearance)
                                .offset(y: lineSprings.offset(for: row, at: motionTime))
                            }
                        }
                        // Give the first and last rows enough room to reach the follow anchor.
                        .scrollTargetLayout()
                        .padding(.top, scrollViewport.topInset)
                        .padding(.bottom, scrollViewport.bottomInset)
                    }
                    .frame(height: scrollViewport.scrollHeight)
                    .offset(y: -scrollViewport.overscan)
                    .frame(height: scrollViewport.height, alignment: .top)
                    .accessibilityIdentifier("lyrics.timed")
                    .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { _, size in
                        guard size.height > 0, let target else { return }
                        scroll(to: target, animated: false, reader: reader,
                               anchor: scrollViewport.followAnchor(rowHeight: rowHeights[target] ?? 0))
                    }
                    .onScrollGeometryChange(for: Double.self) { geometry in
                        geometry.contentOffset.y
                    } action: { before, after in
                        // Offset rows by the distance the scroll actually moved, in the update that lands it.
                        // `scrollTo` lands a frame or two after the request, so offsets applied at request
                        // time would push rows past their slot until the scroll catches up.
                        guard !reduceMotion, let reference = springReference else { return }
                        springReference = nil
                        moveSprings(reference: reference, delta: after - before)
                    }
                    .onScrollTargetVisibilityChange(idType: LyricsTimeline.Row.self, threshold: 0.01) { rows in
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
                               anchor: scrollViewport.followAnchor(rowHeight: rowHeights[current] ?? 0))
                    }
                    .onChange(of: choices) {
                        stopSpring()
                        if let target {
                            reader.scrollTo(target, anchor: scrollViewport.followAnchor(rowHeight: rowHeights[target] ?? 0))
                        }
                    }
                }
            }
        }
        // Fade rows out at the edges instead of slicing them in half; the mask also clips.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 64)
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
            } catch { }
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
                // A new scroll interaction or hiding the surface cancels the countdown.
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

    private func stopSpring() {
        springReference = nil
        lineSprings.stop()
    }

    private func moveSprings(reference: LyricsTimeline.Row, delta: Double) {
        lineSprings.move(rows: timeline.rows + (credit == nil ? [] : [.group(timeline.groups.count)]),
                         reference: reference, delta: delta, at: Date.now.timeIntervalSinceReferenceDate)
    }

    private func scroll(to row: LyricsTimeline.Row, animated: Bool, reader: ScrollViewProxy, anchor: UnitPoint) {
        if !animated || reduceMotion {
            stopSpring()
        } else {
            springReference = row
        }
        reader.scrollTo(row, anchor: anchor)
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

    private func group(at index: Int, highlighted: Bool, focus: LyricsTimeline.Row?, time: Double,
                       followAnchor: UnitPoint, scaleInset: CGFloat,
                       seek: @escaping (UnitPoint) -> Void) -> some View {
        let group = timeline.groups[index]
        let glowEnabled = appearance.fullscreenLyricsGlow && !reduceMotion && contrast != .increased && !isBrowsing
        return FullscreenLyricGroupRow(
            index: index, group: group, auxiliary: auxiliary?.lines[index], choices: choices,
            appearance: FullscreenLyricAppearance(row: .group(index), focus: focus, highlighted: highlighted,
                                                  browsing: isBrowsing, enhanced: timeline.hasWordTiming),
            highlighted: highlighted, hasWordTiming: timeline.hasWordTiming, isBrowsing: isBrowsing,
            time: group.renderTime(at: time, trailingDuration: glowEnabled && timeline.hasWordTiming ? 500 : 0),
            scaleInset: scaleInset, followAnchor: followAnchor, glowEnabled: glowEnabled,
            animation: lyricsMotion(duration: 0.32), seek: seek
        )
        .equatable()
    }

    private func interlude(_ gap: LyricsTimeline.Interlude, focus: LyricsTimeline.Row?,
                           at milliseconds: Double, scaleInset: CGFloat) -> some View {
        let sizeScale = 40 / (19.0 * 96 / 72 * 1.08)
        let isDuet = timeline.groups[gap.nextGroupIndex].lines[0].isDuet
        let appearance = FullscreenLyricAppearance(row: .interlude(gap), focus: focus,
                                                  highlighted: focus == .interlude(gap), browsing: isBrowsing, enhanced: true)
        return LyricsRowEffects(opacity: contrast != .increased ? appearance.opacity : 1,
                                blur: contrast != .increased ? appearance.blur : 0,
                                scale: 1, scaleInset: scaleInset,
                                trailing: !timeline.hasWordTiming && isDuet) { rowOpacity in
            LyricsInterludeDots(gap: gap, milliseconds: gap.renderTime(at: milliseconds), isBrowsing: isBrowsing,
                                isDuet: isDuet, sizeScale: sizeScale, rowOpacity: rowOpacity)
                .frame(maxWidth: .infinity, alignment: isDuet ? .trailing : .leading)
        }
            .animation(lyricsMotion(duration: 0.32), value: appearance)
            .animation(lyricsMotion(duration: 0.32), value: isBrowsing)
            .padding(.vertical, 13 * sizeScale)
    }
}

/// Skips redrawing karaoke text and blur for rows whose visible inputs did not change this frame.
private struct FullscreenLyricGroupRow: View, Equatable {
    @Environment(\.colorSchemeContrast) private var contrast

    let index: Int
    let group: LyricsTimeline.Group
    let auxiliary: [LyricsAuxiliaryTracks.Line]?
    let choices: LyricsAuxiliaryChoices
    let appearance: FullscreenLyricAppearance
    let highlighted: Bool
    let hasWordTiming: Bool
    let isBrowsing: Bool
    let time: Double
    let scaleInset: CGFloat
    let followAnchor: UnitPoint
    let glowEnabled: Bool
    let animation: Animation?
    let seek: (UnitPoint) -> Void

    /// Group and auxiliary content are fixed by the index for one timeline identity.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.index == rhs.index && lhs.choices == rhs.choices && lhs.appearance == rhs.appearance
            && lhs.highlighted == rhs.highlighted && lhs.hasWordTiming == rhs.hasWordTiming
            && lhs.isBrowsing == rhs.isBrowsing && lhs.time == rhs.time && lhs.scaleInset == rhs.scaleInset
            && lhs.followAnchor == rhs.followAnchor && lhs.animation == rhs.animation
            && lhs.glowEnabled == rhs.glowEnabled
    }

    var body: some View {
        Button { seek(followAnchor) } label: {
            LyricsRowEffects(opacity: contrast != .increased ? appearance.opacity : 1,
                             blur: contrast != .increased ? appearance.blur : 0,
                             scale: appearance.scale, scaleInset: scaleInset,
                             trailing: !hasWordTiming && group.lines[0].isDuet) { rowOpacity in
                VStack(spacing: 4) {
                    ForEach(group.lines.indices, id: \.self) { lineIndex in
                        PlaybackLyricLine(line: group.lines[lineIndex], auxiliary: auxiliary?[lineIndex],
                                          choices: choices, highlighted: highlighted, hasWordTiming: hasWordTiming,
                                          isBrowsing: isBrowsing, time: time, inactiveOpacity: 0.35,
                                          rowOpacity: rowOpacity, immersive: true, glowEnabled: glowEnabled)
                    }
                }
            }
            .animation(animation, value: appearance)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onKeyPress(.return) {
            seek(followAnchor)
            return .handled
        }
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityIdentifier("lyrics.line.\(index)")
    }
}
