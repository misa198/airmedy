package me.misa198.airmedy.lyrics

import kotlin.math.max
import kotlin.math.min

/** Playback timing shared by lyrics surfaces (`LyricsTimeline.swift`). Line and word times are in milliseconds. */
class LyricsTimeline(lines: List<LyricLine>, format: LyricsFormat, hasWordTiming: Boolean = false) {
    sealed interface Row {
        data class Group(val index: Int) : Row
        data class Interlude(val gap: LyricsInterlude) : Row
    }

    class Group(val lines: List<LyricLine>) {
        val seekTime: Int get() = lines[0].startTime
        val startTime: Int get() = lines.minOf(LyricLine::startTime)
        val endTime: Int get() = lines.maxOf(LyricLine::endTime)

        /** Pins time outside every line and word span, including an optional visual release. */
        fun renderTime(milliseconds: Double, trailingDuration: Double = 0.0): Double {
            if (!milliseconds.isFinite()) return milliseconds
            var start = Int.MAX_VALUE
            var end = Int.MIN_VALUE
            for (line in lines) {
                start = min(start, line.startTime)
                end = max(end, line.endTime)
                for (word in line.words) {
                    start = min(start, word.startTime)
                    end = max(end, word.endTime)
                }
            }
            if (start > end) return milliseconds
            return min(max(milliseconds, start.toDouble() - 1), end.toDouble() + trailingDuration)
        }
    }

    data class Frame(
        val playing: Set<Int> = emptySet(),
        val highlighted: Set<Int> = emptySet(),
        val focus: Row? = null,
    )

    private class Bounds(val group: Int, val start: Double, val end: Double, val latestEnd: Double)

    val groups: List<Group>
    val rows: List<Row>
    val hasWordTiming: Boolean = format == LyricsFormat.TTML && hasWordTiming
    private val bounds: List<Bounds>

    init {
        val grouped = mutableListOf<MutableList<LyricLine>>()
        for (line in lines) {
            val last = grouped.lastOrNull()
            val lastGroup = last?.let(::Group)
            if (line.isBG && last != null && last.size == 1 && !last[0].isBG && lastGroup != null &&
                (format == LyricsFormat.TTML || line.startTime == lastGroup.seekTime || line.startTime < lastGroup.endTime)
            ) {
                last += line
            } else {
                grouped += mutableListOf(line)
            }
        }
        groups = grouped.map(::Group).withIndex()
            .sortedWith(compareBy({ it.value.startTime }, { it.index }))
            .map { it.value }

        val bounds = mutableListOf<Bounds>()
        val rows = mutableListOf<Row>()
        var latestEnd = 0.0
        for ((index, group) in groups.withIndex()) {
            val start = group.startTime.toDouble()
            val end = group.endTime.toDouble()
            if (end > start) {
                if (start - latestEnd >= InterludeMinimum) {
                    rows += Row.Interlude(LyricsInterlude(latestEnd, start, index))
                }
                latestEnd = max(latestEnd, end)
                bounds += Bounds(index, start, end, latestEnd)
            }
            rows += Row.Group(index)
        }
        this.bounds = bounds
        this.rows = rows
    }

    fun frame(milliseconds: Double): Frame {
        if (groups.isEmpty()) return Frame()
        val first = Frame(focus = Row.Group(0))
        if (!milliseconds.isFinite() || bounds.isEmpty()) return first
        val time = max(0.0, milliseconds)

        var lower = 0
        var upper = bounds.size
        while (lower < upper) {
            val middle = lower + (upper - lower) / 2
            if (bounds[middle].start <= time) lower = middle + 1 else upper = middle
        }
        val next = lower
        val previousEnd = if (next > 0) bounds[next - 1].latestEnd else 0.0
        if (next < bounds.size && time >= previousEnd && bounds[next].start - previousEnd >= InterludeMinimum) {
            val nextGroup = bounds[next]
            return Frame(focus = Row.Interlude(LyricsInterlude(previousEnd, nextGroup.start, nextGroup.group)))
        }
        if (next == 0) return first
        if (next == bounds.size && time >= previousEnd) return Frame(focus = Row.Group(groups.lastIndex))

        // A finished group stays lit until the next group starts, including overlapping vocals.
        val latestStart = bounds[next - 1].start
        val playing = mutableSetOf<Int>()
        val highlighted = mutableSetOf<Int>()
        var focus: Row? = null
        for (index in (0 until next).reversed()) {
            val bound = bounds[index]
            if (bound.latestEnd <= latestStart) break
            if (bound.end <= latestStart) continue
            highlighted += bound.group
            if (time < bound.end) playing += bound.group
            focus = Row.Group(bound.group)
        }
        return Frame(playing, highlighted, focus)
    }

    companion object {
        private const val InterludeMinimum = 7_000.0

        fun wordProgress(startTime: Int, endTime: Int, milliseconds: Double): Double {
            val start = startTime.toDouble()
            val end = endTime.toDouble()
            if (!milliseconds.isFinite() || milliseconds < start) return 0.0
            if (milliseconds >= end) return 1.0
            return (milliseconds - start) / (end - start)
        }
    }
}

data class LyricsInterlude(val startTime: Double, val endTime: Double, val nextGroupIndex: Int) {
    fun isDotLit(index: Int, milliseconds: Double): Boolean {
        if (milliseconds >= endTime) return false
        val lightTime = endTime - (DOT_COUNT - index) * 1_000.0
        return milliseconds >= max(startTime, lightTime)
    }

    /** Pins time outside the countdown so idle dots keep identical inputs between frames. */
    fun renderTime(milliseconds: Double): Double = min(max(milliseconds, startTime - 1), endTime)

    companion object {
        const val DOT_COUNT = 3
    }
}
