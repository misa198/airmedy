package me.misa198.airmedy.lyrics

/** LRC-family parser shared with the macOS app (`LrcLyricsParser.swift`). Times are milliseconds. */
object LrcLyricsParser {
    /** `999:59.999`, the largest LRC-family timestamp. */
    const val MAX_TIMESTAMP = 999 * 60_000 + 59 * 1000 + 999

    fun parse(text: String): LyricParseResult {
        val parser = LrcParser()
        for (rawLine in text.split('\n')) parser.consume(LyricsParsingText.trim(rawLine))
        return parser.finish()
    }
}

private sealed interface LrcToken {
    data class Time(val value: Int) : LrcToken
    data class Text(val value: String) : LrcToken
}

private val LrcToken.text: String? get() = (this as? LrcToken.Text)?.value
private val LrcToken.time: Int? get() = (this as? LrcToken.Time)?.value

private class LrcWord(var word: String, val startTime: Int, var endTime: Int)

/** Reference type so translations can target a line by identity. */
private class LrcLine(val startTime: Int, var endTime: Int, val words: MutableList<LrcWord>) {
    var isBG = false
    val translations = mutableListOf<String>()
}

private class LineFeatures(val firstTextIndex: Int?, val isWordSync: Boolean, val isBG: Boolean, val text: String)

private class LrcParser {
    private val metadata = mutableListOf<LyricMetadataEntry>()
    private val lines = mutableListOf<LrcLine>()

    /** The previous main line group (a repeated `[t1][t2]text` line yields several). */
    private var lastMainLines: List<LrcLine> = emptyList()

    /** The earliest line seen at each start time; timed translations may follow any earlier line. */
    private val mainLinesByStartTime = mutableMapOf<Int, LrcLine>()

    fun consume(line: String) {
        if (line.isEmpty()) return
        // Comments are dropped only when the line starts with a marker.
        if (line.startsWith("#") || line.startsWith("//")) return
        metadataPair(line)?.let { (key, value) ->
            merge(key, value)
            return
        }

        val tokens = tokenize(line)
        // An untimed line translates the line group right before it.
        if (tokens.all { it.text != null }) {
            appendTranslation(line, emptyList())
            return
        }

        val features = features(tokens)
        // A timestamp-only line is the explicit end time of the previous line group.
        if (LyricsParsingText.isBlank(features.text)) {
            appendExplicitEndTime(tokens)
            return
        }

        val newLines = if (features.isWordSync) parseWordSyncLine(tokens, features) else parsePlainLines(tokens, features)
        if (newLines.isEmpty()) return
        if (features.isBG) {
            for (newLine in newLines) {
                newLine.isBG = true
                trimBackgroundVocalParentheses(newLine.words)
            }
        }
        lines += newLines
        lastMainLines = newLines
        for (newLine in newLines) mainLinesByStartTime.getOrPut(newLine.startTime) { newLine }
    }

    fun finish(): LyricParseResult {
        // Repeated lines were expanded, so restore time order (stable sort).
        val sorted = lines.sortedBy(LrcLine::startTime)
        resolveEndTimes(sorted)
        val output = sorted.map { line ->
            LyricLine(
                words = line.words.map { LyricWord(it.startTime, it.endTime, it.word) },
                translatedLyric = line.translations.firstOrNull().orEmpty(),
                translations = line.translations.map { LyricAuxiliaryText(null, it) },
                isBG = line.isBG,
                startTime = line.startTime,
                endTime = line.endTime,
            )
        }
        return LyricParseResult(output, metadata.toList())
    }

    // Metadata

    private fun metadataPair(line: String): Pair<String, String>? {
        val match = MetadataLine.matchEntire(line) ?: return null
        val trimmed = LyricsParsingText.trim(match.groupValues[2])
        return if (trimmed.isEmpty()) null else match.groupValues[1].lowercase() to trimmed
    }

    /** Repeated keys merge their values in order without duplicates. */
    private fun merge(key: String, value: String) {
        val index = metadata.indexOfFirst { it.key == key }
        if (index >= 0) {
            val entry = metadata[index]
            if (value !in entry.values) metadata[index] = entry.copy(values = entry.values + value)
        } else {
            metadata += LyricMetadataEntry(key, listOf(value))
        }
    }

    // Lines

    private fun tokenize(line: String): List<LrcToken> {
        val tokens = mutableListOf<LrcToken>()
        var lastIndex = 0
        for (match in Timestamp.findAll(line)) {
            if (match.range.first > lastIndex) tokens += LrcToken.Text(line.substring(lastIndex, match.range.first))
            tokens += LrcToken.Time(timestampValue(match.groupValues[1], match.groupValues[2], match.groupValues[3]))
            lastIndex = match.range.last + 1
        }
        if (lastIndex < line.length) tokens += LrcToken.Text(line.substring(lastIndex))
        return tokens
    }

    private fun features(tokens: List<LrcToken>): LineFeatures {
        val firstTextIndex = tokens.indexOfFirst { it.text != null }.takeIf { it >= 0 }
        // A word-synced line needs a leading timestamp and a timestamp after its first text.
        val isWordSync = firstTextIndex != null && firstTextIndex > 0 &&
            tokens.subList(firstTextIndex + 1, tokens.size).any { it.time != null }
        val text = tokens.mapNotNull { it.text }.joinToString("")
        return LineFeatures(firstTextIndex, isWordSync, isBackgroundVocalText(text), text)
    }

    /** Records `text` as a translation when its timing matches lines already seen. */
    private fun appendTranslation(text: String, baseTimes: List<Int>): Boolean {
        if (LyricsParsingText.isBlank(text)) return false
        val targets = if (baseTimes.isEmpty()) {
            lastMainLines
        } else {
            // A repeated-line translation needs a host for every timestamp.
            baseTimes.map { mainLinesByStartTime[it] ?: return false }
        }
        if (targets.isEmpty()) return false
        for (line in targets) line.translations += text
        return true
    }

    /**
     * Ends only the last line of the previous group, and only when it has no end time yet and the
     * timestamp is after its start.
     */
    private fun appendExplicitEndTime(tokens: List<LrcToken>) {
        val endTime = tokens.lastOrNull { it.time != null }?.time ?: return
        val line = lastMainLines.lastOrNull() ?: return
        if (line.endTime == -1 && endTime > line.startTime) line.endTime = endTime
    }

    private fun parsePlainLines(tokens: List<LrcToken>, features: LineFeatures): List<LrcLine> {
        val baseTimes = mutableListOf<Int>()
        for (token in tokens.subList(0, features.firstTextIndex ?: tokens.size)) {
            val time = token.time
            if (time != null && time !in baseTimes) baseTimes += time
        }
        if (!features.isBG && appendTranslation(features.text, baseTimes)) return emptyList()
        return baseTimes.map { LrcLine(it, -1, mutableListOf(LrcWord(features.text, it, -1))) }
    }

    private fun parseWordSyncLine(tokens: List<LrcToken>, features: LineFeatures): List<LrcLine> {
        val firstTextIndex = features.firstTextIndex ?: return emptyList()
        val baseTime = tokens.first().time ?: return emptyList()
        val delayTime = tokens[firstTextIndex - 1].time ?: return emptyList()
        if (!features.isBG && appendTranslation(features.text, listOf(baseTime))) return emptyList()

        // The first syllable starts at the last timestamp before the text; earlier repeated-line
        // timestamps are ignored for word-synced lines.
        val syllables = mutableListOf<LrcWord>()
        var explicitEnd: Int? = null
        val currentText = StringBuilder()
        var syllableStart = delayTime
        for (index in firstTextIndex until tokens.size) {
            when (val token = tokens[index]) {
                is LrcToken.Text -> currentText.append(token.value)
                is LrcToken.Time -> {
                    if (currentText.isNotEmpty()) {
                        syllables += LrcWord(currentText.toString(), syllableStart, token.value)
                        currentText.clear()
                    }
                    syllableStart = token.value
                    if (index == tokens.lastIndex) explicitEnd = token.value
                }
            }
        }
        if (currentText.isNotEmpty()) syllables += LrcWord(currentText.toString(), syllableStart, -1)
        val words = if (isWordSyncLyric(syllables, baseTime)) syllables else mutableListOf(LrcWord(features.text, baseTime, -1))
        return listOf(LrcLine(baseTime, explicitEnd ?: -1, words))
    }

    private companion object {
        val Timestamp = Regex("(?:\\[|<)([0-9]{1,3}):([0-9]{1,2})(?:[:.]([0-9]{1,6}))?(?:\\]|>)")
        val MetadataLine = Regex("^\\[\\s*([a-zA-Z]+)\\s*:\\s*(.*?)\\s*\\]$")

        /** Short millisecond parts are right-padded (`.1` is 100 ms); longer ones are truncated. */
        fun timestampValue(minutes: String, seconds: String, milliseconds: String): Int =
            minutes.toInt() * 60_000 + seconds.toInt() * 1000 + (milliseconds + "000").take(3).toInt()

        /** The whole text is wrapped in half- or full-width parentheses with something inside. */
        fun isBackgroundVocalText(text: String): Boolean {
            if (text.length <= 2) return false
            return (text.first() == '(' || text.first() == '（') && (text.last() == ')' || text.last() == '）')
        }

        fun trimBackgroundVocalParentheses(words: MutableList<LrcWord>) {
            if (words.isEmpty()) return
            words[0].word = words[0].word.drop(1)
            words[words.lastIndex].word = words[words.lastIndex].word.dropLast(1)
        }

        fun isWordSyncLyric(words: List<LrcWord>, startTime: Int): Boolean {
            val first = words.firstOrNull() ?: return false
            return words.size > 1 || first.startTime != startTime
        }

        /**
         * Open line ends take the next line's start; the last line-synced line gets the maximum
         * timestamp; a trailing open syllable on the last line lasts one second.
         */
        fun resolveEndTimes(lines: List<LrcLine>) {
            for ((index, line) in lines.withIndex()) {
                val isLastLine = index == lines.lastIndex
                if (line.endTime == -1) {
                    if (isLastLine && !isWordSyncLyric(line.words, line.startTime)) {
                        line.endTime = LrcLyricsParser.MAX_TIMESTAMP
                    } else if (!isLastLine) {
                        line.endTime = lines[index + 1].startTime
                    }
                }
                for (wordIndex in line.words.indices) {
                    val word = line.words[wordIndex]
                    if (word.endTime != -1) continue
                    if (wordIndex + 1 < line.words.size) {
                        word.endTime = line.words[wordIndex + 1].startTime
                    } else if (isLastLine && line.endTime == -1) {
                        word.endTime = word.startTime + 1000
                        line.endTime = word.endTime
                    } else {
                        word.endTime = line.endTime
                    }
                }
            }
        }
    }
}
