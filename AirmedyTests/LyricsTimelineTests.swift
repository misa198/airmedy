import XCTest
@testable import Airmedy

final class LyricsTimelineTests: XCTestCase {
    func testInterludesUseTheLatestEndOfOverlappingLines() {
        var duet = line(19_000, 20_000)
        duet.isDuet = true
        let timeline = LyricsTimeline(lines: [
            line(7_000, 12_000), line(8_000, 9_000), duet
        ], format: .ttml)
        XCTAssertEqual(timeline.frame(at: 0).focus,
                       .interlude(.init(startTime: 0, endTime: 7_000, nextGroupIndex: 0)))
        XCTAssertEqual(timeline.frame(at: 7_000).playing, [0])
        XCTAssertEqual(timeline.frame(at: 8_999).playing, [0, 1])
        XCTAssertEqual(timeline.frame(at: 9_000).playing, [0])
        XCTAssertEqual(timeline.frame(at: 11_999).highlighted, [0, 1])
        let gap = LyricsTimeline.Interlude(startTime: 12_000, endTime: 19_000, nextGroupIndex: 2)
        XCTAssertEqual(timeline.frame(at: 12_000), .init(focus: .interlude(gap)))
        XCTAssertEqual(Array(timeline.rows.suffix(2)), [.interlude(gap), .group(gap.nextGroupIndex)])
        XCTAssertTrue(timeline.groups[gap.nextGroupIndex].lines[0].isDuet)
        XCTAssertEqual(timeline.frame(at: 19_000).highlighted, [2])
        XCTAssertEqual(timeline.frame(at: 20_000), .init(focus: .group(2)))
        XCTAssertEqual(timeline.frame(at: 8_000).focus, .group(0))
    }

    func testInterludeLightsDotsInTheLastThreeSecondsAndDimsAtTheEnd() {
        let gap = LyricsTimeline.Interlude(startTime: 2_000, endTime: 10_000, nextGroupIndex: 0)
        func dots(at time: Double) -> [Bool] {
            (0..<LyricsTimeline.Interlude.dotCount).map { gap.isDotLit($0, at: time) }
        }
        XCTAssertEqual(dots(at: 6_999), [false, false, false])
        XCTAssertEqual(dots(at: 7_000), [true, false, false])
        XCTAssertEqual(dots(at: 7_999), [true, false, false])
        XCTAssertEqual(dots(at: 8_000), [true, true, false])
        XCTAssertEqual(dots(at: 8_999), [true, true, false])
        XCTAssertEqual(dots(at: 9_000), [true, true, true])
        XCTAssertEqual(dots(at: 9_999), [true, true, true])
        XCTAssertEqual(dots(at: 10_000), [false, false, false])
        XCTAssertEqual(dots(at: 10_001), [false, false, false])
        XCTAssertEqual(dots(at: 6_999), [false, false, false]) // Seek back before the countdown.
    }

    func testRenderTimePinsInactiveRowsWithoutChangingWordProgressOrDots() {
        // A word may start before its line and end after it.
        let group = LyricsTimeline.Group(lines: [LyricLine(words: [
            LyricWord(startTime: 900, endTime: 1_500, word: "a "),
            LyricWord(startTime: 1_500, endTime: 2_300, word: "b")
        ], startTime: 1_000, endTime: 2_000)])
        XCTAssertEqual(group.renderTime(at: 0), group.renderTime(at: 899))
        XCTAssertEqual(group.renderTime(at: 2_300), group.renderTime(at: 60_000))
        XCTAssertEqual(group.renderTime(at: 1_200), 1_200)
        XCTAssertEqual(group.renderTime(at: 2_500, trailingDuration: 500), 2_500)
        XCTAssertEqual(group.renderTime(at: 60_000, trailingDuration: 500),
                       group.renderTime(at: 60_000) + 500)
        for time in stride(from: 0.0, through: 3_000, by: 50) {
            for word in group.lines[0].words {
                XCTAssertEqual(LyricsTimeline.wordProgress(startTime: word.startTime, endTime: word.endTime, at: time),
                               LyricsTimeline.wordProgress(startTime: word.startTime, endTime: word.endTime,
                                                           at: group.renderTime(at: time)))
            }
        }

        let gap = LyricsTimeline.Interlude(startTime: 2_000, endTime: 10_000, nextGroupIndex: 0)
        XCTAssertEqual(gap.renderTime(at: 0), gap.renderTime(at: 1_999))
        XCTAssertEqual(gap.renderTime(at: 10_000), gap.renderTime(at: 20_000))
        for time in stride(from: 0.0, through: 12_000, by: 250) {
            for dot in 0..<LyricsTimeline.Interlude.dotCount {
                XCTAssertEqual(gap.isDotLit(dot, at: time), gap.isDotLit(dot, at: gap.renderTime(at: time)))
            }
        }
    }

    func testPresentationClockHoldsSmallBackwardCorrectionsButFollowsSeeks() {
        let clock = LyricsPresentationClock()
        XCTAssertEqual(clock.milliseconds(for: 10_020), 10_020) // Extrapolated past a line boundary.
        XCTAssertEqual(clock.milliseconds(for: 9_980), 10_020)  // A late sample must not return to the old line.
        XCTAssertEqual(clock.milliseconds(for: 10_010), 10_020)
        XCTAssertEqual(clock.milliseconds(for: 10_030), 10_030)
        XCTAssertEqual(clock.milliseconds(for: 4_000), 4_000)   // Backward seek.
        XCTAssertEqual(clock.milliseconds(for: 4_000 - LyricsPresentationClock.backwardTolerance),
                       4_000)
    }

    func testShortGapHoldsLineUntilTheNextLineStarts() {
        let timeline = LyricsTimeline(lines: [
            line(1_000, 2_000), line(8_999, 10_000)
        ], format: .lrc)
        XCTAssertEqual(timeline.frame(at: 0), .init(focus: .group(0)))
        XCTAssertEqual(timeline.frame(at: 8_998), .init(highlighted: [0], focus: .group(0)))
        XCTAssertEqual(timeline.frame(at: 8_999), .init(playing: [1], highlighted: [1], focus: .group(1)))
        XCTAssertEqual(timeline.frame(at: 2_000), .init(highlighted: [0], focus: .group(0)))
    }

    func testLineSeekResumesFollowingOnlyWhenPlaybackMovesOn() {
        let beforeSeek = ContinuousClock.now
        let afterSeek = beforeSeek + .milliseconds(100)
        var seek = LyricsLineSeek()
        XCTAssertFalse(seek.canFollow(.group(0), sampledAt: beforeSeek))

        seek.acknowledgement = (afterSeek, .group(1))
        XCTAssertFalse(seek.canFollow(.group(0), sampledAt: beforeSeek))
        XCTAssertFalse(seek.canFollow(.group(1), sampledAt: afterSeek))
        XCTAssertTrue(seek.canFollow(.group(3), sampledAt: afterSeek + .seconds(1)))
    }

    func testResumingLyricsFollowAnimatesEvenWhenActiveLineIsOffscreen() {
        let active = LyricsTimeline.Row.group(0)
        let visible: Set<LyricsTimeline.Row> = [.group(3)]

        XCTAssertTrue(LyricsFollowState.resuming.animatesScroll(from: nil, to: active, visibleRows: visible))
        XCTAssertFalse(LyricsFollowState.following.animatesScroll(from: active, to: active, visibleRows: visible))
    }

    func testTTMLBackgroundStaysWithItsLead() {
        let first = LyricWord(startTime: 1_000, endTime: 1_300, word: "First ")
        let second = LyricWord(startTime: 1_500, endTime: 2_000, word: "second")
        var lead = line(1_000, 2_000)
        lead.words = [first, second]
        var background = line(900, 1_950)
        background.isBG = true
        let ttml = LyricsTimeline(lines: [lead, background], format: .ttml, hasWordTiming: true)
        XCTAssertEqual(ttml.groups.count, 1)
        XCTAssertEqual(ttml.groups.first?.seekTime, 1_000)
        XCTAssertEqual(ttml.frame(at: 900).playing, [0])

        let lrc = LyricsTimeline(lines: [lead], format: .lrc)
        XCTAssertEqual(lrc.frame(at: 1_000).highlighted, [0])
        XCTAssertFalse(lrc.hasWordTiming)
    }

    func testWordProgressTracksPlaybackAcrossTheFullSungInterval() {
        func progress(at time: Double) -> Double {
            LyricsTimeline.wordProgress(startTime: 1_000, endTime: 1_400, at: time)
        }
        XCTAssertEqual(progress(at: 999), 0)
        XCTAssertEqual(progress(at: 1_000), 0)
        XCTAssertEqual(progress(at: 1_100), 0.25)
        XCTAssertEqual(progress(at: 1_300), 0.75)
        XCTAssertEqual(progress(at: 1_400), 1)
        XCTAssertEqual(progress(at: 2_000), 1)
        XCTAssertEqual(progress(at: 1_100), 0.25)
        XCTAssertEqual(LyricsTimeline.wordProgress(startTime: 1_000, endTime: 1_000, at: 999), 0)
        XCTAssertEqual(LyricsTimeline.wordProgress(startTime: 1_000, endTime: 1_000, at: 1_000), 1)
    }

    func testPlaybackPositionProjectionFollowsSamplesAndFreezesOnPause() {
        var snapshot = PlaybackSnapshot()
        let sampledAt = ContinuousClock.now
        snapshot.current = Track(duration: 10)
        snapshot.position = 5
        snapshot.positionSampledAt = sampledAt
        snapshot.state = .playing
        XCTAssertEqual(snapshot.lyricsPosition(at: sampledAt + .milliseconds(50)), 5.05, accuracy: 0.0001)
        XCTAssertEqual(snapshot.lyricsPosition(at: sampledAt + .seconds(1)), 5.5)

        snapshot.position = 1
        snapshot.positionSampledAt = sampledAt + .seconds(1)
        XCTAssertEqual(snapshot.lyricsPosition(at: sampledAt + .seconds(1)), 1)
        snapshot.state = .paused
        XCTAssertEqual(snapshot.lyricsPosition(at: sampledAt + .seconds(2)), 1)

        snapshot.state = .playing
        snapshot.position = 9.9
        snapshot.positionSampledAt = sampledAt
        XCTAssertEqual(snapshot.lyricsPosition(at: sampledAt + .seconds(1)), 10)
    }

    private func line(_ start: Int, _ end: Int) -> LyricLine {
        LyricLine(words: [LyricWord(startTime: start, endTime: end, word: "Lyrics")],
                  startTime: start, endTime: end)
    }
}
