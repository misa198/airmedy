/// Playback timing shared by lyrics surfaces. Line and word times are in milliseconds.
nonisolated struct LyricsTimeline: Sendable {
    enum Row: Hashable, Sendable {
        case group(Int)
        case interlude(Interlude)
    }

    struct Interlude: Hashable, Sendable {
        static let dotCount = 3

        let startTime: Double
        let endTime: Double
        let nextGroupIndex: Int

        func isDotLit(_ index: Int, at milliseconds: Double) -> Bool {
            guard milliseconds < endTime else { return false }
            let lightTime = endTime - Double(Self.dotCount - index) * 1_000
            return milliseconds >= max(startTime, lightTime)
        }

        /// Pins time outside the countdown so idle dots keep identical inputs between frames.
        func renderTime(at milliseconds: Double) -> Double {
            min(max(milliseconds, startTime - 1), endTime)
        }
    }

    struct Group: Sendable {
        var lines: [LyricLine]
        var seekTime: Int { lines[0].startTime }
        var startTime: Int { lines.map(\.startTime).min() ?? seekTime }
        var endTime: Int { lines.map(\.endTime).max() ?? startTime }

        /// Pins time outside every line and word span, including an optional visual release.
        func renderTime(at milliseconds: Double, trailingDuration: Double = 0) -> Double {
            guard milliseconds.isFinite else { return milliseconds }
            var start = Int.max
            var end = Int.min
            for line in lines {
                start = min(start, line.startTime)
                end = max(end, line.endTime)
                for word in line.words {
                    start = min(start, word.startTime)
                    end = max(end, word.endTime)
                }
            }
            guard start <= end else { return milliseconds }
            return min(max(milliseconds, Double(start) - 1), Double(end) + trailingDuration)
        }
    }

    struct Frame: Equatable, Sendable {
        var playing = Set<Int>()
        var highlighted = Set<Int>()
        var focus: Row?
    }

    let groups: [Group]
    let rows: [Row]
    let hasWordTiming: Bool

    private struct Bounds: Sendable {
        let group: Int
        let start: Double
        let end: Double
        let latestEnd: Double
    }

    private static let interludeMinimum = 7_000.0
    private let bounds: [Bounds]

    init(lines: [LyricLine], format: LyricsFormat, hasWordTiming: Bool = false) {
        var groups: [Group] = []
        for line in lines {
            if line.isBG, let last = groups.indices.last, groups[last].lines.count == 1,
               !groups[last].lines[0].isBG,
               format == .ttml || line.startTime == groups[last].seekTime || line.startTime < groups[last].endTime {
                groups[last].lines.append(line)
            } else {
                groups.append(Group(lines: [line]))
            }
        }
        self.groups = groups.enumerated()
            .sorted { ($0.element.startTime, $0.offset) < ($1.element.startTime, $1.offset) }
            .map(\.element)
        self.hasWordTiming = format == .ttml && hasWordTiming

        var bounds: [Bounds] = []
        var rows: [Row] = []
        var latestEnd = 0.0
        for (index, group) in self.groups.enumerated() {
            let start = Double(group.startTime)
            let end = Double(group.endTime)
            if end > start {
                if start - latestEnd >= Self.interludeMinimum {
                    rows.append(.interlude(Interlude(startTime: latestEnd, endTime: start, nextGroupIndex: index)))
                }
                latestEnd = max(latestEnd, end)
                bounds.append(Bounds(group: index, start: start, end: end, latestEnd: latestEnd))
            }
            rows.append(.group(index))
        }
        self.bounds = bounds
        self.rows = rows
    }

    func frame(at milliseconds: Double) -> Frame {
        guard !groups.isEmpty else { return Frame() }
        let first = Frame(focus: .group(0))
        guard milliseconds.isFinite, !bounds.isEmpty else { return first }
        let time = max(0, milliseconds)

        var lower = 0
        var upper = bounds.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if bounds[middle].start <= time { lower = middle + 1 }
            else { upper = middle }
        }
        let next = lower
        let previousEnd = next > 0 ? bounds[next - 1].latestEnd : 0
        if next < bounds.count, time >= previousEnd,
           bounds[next].start - previousEnd >= Self.interludeMinimum {
            let nextGroup = bounds[next]
            return Frame(focus: .interlude(Interlude(startTime: previousEnd, endTime: nextGroup.start,
                                                    nextGroupIndex: nextGroup.group)))
        }
        guard next > 0 else { return first }
        if next == bounds.count, time >= previousEnd {
            return Frame(focus: .group(groups.count - 1))
        }

        // A finished group stays lit until the next group starts, including overlapping vocals.
        let latestStart = bounds[next - 1].start
        var frame = Frame()
        for index in (0..<next).reversed() {
            let bound = bounds[index]
            guard bound.latestEnd > latestStart else { break }
            guard bound.end > latestStart else { continue }
            frame.highlighted.insert(bound.group)
            if time < bound.end { frame.playing.insert(bound.group) }
            frame.focus = .group(bound.group)
        }
        return frame
    }

    static func wordProgress(startTime: Int, endTime: Int, at milliseconds: Double) -> Double {
        let start = Double(startTime)
        let end = Double(endTime)
        guard milliseconds.isFinite, milliseconds >= start else { return 0 }
        guard milliseconds < end else { return 1 }
        return (milliseconds - start) / (end - start)
    }
}
