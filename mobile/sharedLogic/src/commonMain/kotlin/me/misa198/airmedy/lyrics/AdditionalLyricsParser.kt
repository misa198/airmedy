package me.misa198.airmedy.lyrics

import kotlin.math.roundToInt

/** Ports the macOS YRC, QRC, Lyricify Lines, Syllable, and Quick Export parsers. See NOTICES. */
internal object AdditionalLyricsParser {
    private val lineStamp = Regex("""^\[([0-9]+),([0-9]+)\]""")
    private val yrcStamp = Regex("""\(([0-9]+),([0-9]+),0\)""")
    private val qrcStamp = Regex("""\(([0-9]+),([0-9]+)\)""")
    private val syllableStamp = Regex("""^\[([0-9]+)\]""")
    private val backgroundLine = Regex("""[(（](.+)[)）]""")
    private val sectionHeader = Regex("""\[([a-zA-Z]+):.+\]""")
    private val auxiliaryStamp = Regex("""\[((?:[0-9]++:)*+[0-9]++(?:\.[0-9]++)?)\](.*)""")

    fun detect(content: String): LyricsFormat? {
        var candidate: LyricsFormat? = null
        for (line in trimmedLines(content)) {
            if (line == "[Lyricify Quick Export]" || (line.startsWith("[lyrics:") && line.endsWith("]"))) {
                return LyricsFormat.LQE
            }
            if (line == "[type:LyricifyLines]") return LyricsFormat.LYL
            if (candidate != null && candidate != LyricsFormat.LYL) continue
            if (lineStamp.containsMatchIn(line)) {
                candidate = when {
                    yrcStamp.containsMatchIn(line) -> LyricsFormat.YRC
                    qrcStamp.containsMatchIn(line) -> LyricsFormat.QRC
                    else -> LyricsFormat.LYL
                }
            } else if (syllableStamp.containsMatchIn(line) && qrcStamp.containsMatchIn(line)) {
                candidate = LyricsFormat.LYS
            }
        }
        return candidate
    }

    fun parse(content: String, format: LyricsFormat): LyricParseResult {
        val lines = trimmedLines(content)
        val parsed = when (format) {
            LyricsFormat.YRC, LyricsFormat.QRC -> lines.mapNotNull { durationLine(it, format == LyricsFormat.YRC) }.toList()
            LyricsFormat.LYL -> lines.mapNotNull(::lyricifyLine).toList()
            LyricsFormat.LYS -> lines.mapNotNull(::syllableLine).toList()
            LyricsFormat.LQE -> quickExport(lines)
            else -> error("Unsupported format: $format")
        }
        return LyricParseResult(parsed, emptyList())
    }

    private fun trimmedLines(content: String): Sequence<String> =
        content.splitToSequence('\n').map(LyricsParsingText::trim)

    private fun durationLine(line: String, prefixTiming: Boolean): LyricLine? {
        val stamp = lineStamp.find(line) ?: return null
        val (start, end) = durationTiming(stamp) ?: return null
        val body = LyricsParsingText.trimStart(line.substring(stamp.range.last + 1))
        val words = parseWords(body, prefixTiming) ?: return null
        if (words.isEmpty()) return null
        val isBackground = stripBackgroundMarkers(words)
        return LyricLine(words = words, isBG = isBackground, startTime = start, endTime = end)
    }

    private fun lyricifyLine(line: String): LyricLine? {
        val stamp = lineStamp.find(line) ?: return null
        val start = stamp.groupValues[1].toIntOrNull() ?: return null
        val end = stamp.groupValues[2].toIntOrNull() ?: return null
        if (end <= start) return null
        val body = line.substring(stamp.range.last + 1)
        val background = backgroundLine.matchEntire(body)
        val text = LyricsParsingText.trim(background?.groupValues?.get(1) ?: body)
        if (text.isEmpty()) return null
        return LyricLine(words = listOf(LyricWord(start, end, text)), isBG = background != null, startTime = start, endTime = end)
    }

    private fun syllableLine(line: String): LyricLine? {
        val stamp = syllableStamp.find(line) ?: return null
        val property = stamp.groupValues[1].toIntOrNull()?.takeIf { it in 0..8 } ?: 0
        val words = parseWords(line.substring(stamp.range.last + 1), prefixTiming = false, keepEmpty = true) ?: return null
        if (words.isEmpty()) return null
        val isBackground = stripBackgroundMarkers(words, if (property < 3) null else property >= 6)
        return LyricLine(words = words, isBG = isBackground, isDuet = property % 3 == 2,
            startTime = words.first().startTime, endTime = words.last().endTime)
    }

    private fun parseWords(body: String, prefixTiming: Boolean, keepEmpty: Boolean = false): MutableList<LyricWord>? {
        val stamps = (if (prefixTiming) yrcStamp else qrcStamp).findAll(body).toList()
        val words = mutableListOf<LyricWord>()
        for ((index, stamp) in stamps.withIndex()) {
            val (start, end) = durationTiming(stamp) ?: return null
            // YRC places the stamp before its text. QRC and LYS place it after.
            val textStart = if (prefixTiming) stamp.range.last + 1 else (stamps.getOrNull(index - 1)?.range?.last ?: -1) + 1
            val textEnd = if (prefixTiming) stamps.getOrNull(index + 1)?.range?.first ?: body.length else stamp.range.first
            if (textStart < textEnd || keepEmpty) words += LyricWord(start, end, body.substring(textStart, textEnd))
        }
        return words
    }

    private fun durationTiming(stamp: MatchResult): Pair<Int, Int>? {
        val start = stamp.groupValues[1].toIntOrNull() ?: return null
        val duration = stamp.groupValues[2].toIntOrNull() ?: return null
        if (duration > Int.MAX_VALUE - start) return null
        return start to start + duration
    }

    private fun stripBackgroundMarkers(words: MutableList<LyricWord>, explicit: Boolean? = null): Boolean {
        val first = words.first().word.firstOrNull()
        val opens = first == '(' || first == '（'
        val last = words.last().word.lastOrNull()
        val closes = last == ')' || last == '）'
        if (!(explicit ?: (opens && closes))) return false
        if (opens) words[0] = words.first().copy(word = words.first().word.drop(1))
        if (closes) words[words.lastIndex] = words.last().copy(word = words.last().word.dropLast(1))
        return true
    }

    private fun quickExport(lines: Sequence<String>): List<LyricLine> {
        val sections = mutableMapOf<String, MutableList<String>>()
        var section: MutableList<String>? = null
        for (line in lines) {
            val header = sectionHeader.matchEntire(line)
            if (header == null) {
                section?.add(line)
            } else {
                val name = header.groupValues[1]
                section = if (name in listOf("lyrics", "translation", "pronunciation") && name !in sections) {
                    mutableListOf<String>().also { sections[name] = it }
                } else null
            }
        }
        val translations = auxiliaryText(sections["translation"].orEmpty())
        val romanizations = auxiliaryText(sections["pronunciation"].orEmpty())
        return sections["lyrics"].orEmpty().mapNotNull(::syllableLine).map { line ->
            val translation = translations[line.startTime]?.removeFirstOrNull()
            val romanization = romanizations[line.startTime]?.removeFirstOrNull()
            line.copy(
                translatedLyric = translation.orEmpty(),
                romanLyric = romanization.orEmpty(),
                translations = listOfNotNull(translation?.let { LyricAuxiliaryText(null, it) }),
                romanizations = listOfNotNull(romanization?.let { LyricAuxiliaryText(null, it) }),
            )
        }
    }

    private fun auxiliaryText(lines: List<String>): Map<Int, ArrayDeque<String>> {
        val texts = mutableMapOf<Int, ArrayDeque<String>>()
        for (line in lines) {
            val match = auxiliaryStamp.matchEntire(line) ?: continue
            val seconds = match.groupValues[1].splitToSequence(':').fold(0.0) { time, part -> time * 60 + part.toDouble() }
            val time = seconds * 1000
            val text = LyricsParsingText.trim(match.groupValues[2])
            if (time < Int.MAX_VALUE.toDouble() + 0.5 && text.isNotEmpty()) {
                texts.getOrPut(time.roundToInt()) { ArrayDeque() }.addLast(text)
            }
        }
        return texts
    }
}
