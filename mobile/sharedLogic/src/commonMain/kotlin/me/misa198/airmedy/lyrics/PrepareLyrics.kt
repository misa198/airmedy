package me.misa198.airmedy.lyrics

/** What the player shows for a selected lyric. */
sealed interface LyricsPlaybackContent {
    data class Plain(val text: String) : LyricsPlaybackContent
    class Timed(val timeline: LyricsTimeline) : LyricsPlaybackContent {
        val auxiliary: LyricsAuxiliaryTracks = LyricsAuxiliaryTracks(timeline)
    }
}

class InvalidLyricsException(message: String, cause: Throwable? = null) : Exception(message, cause)

/** Lyric preparation for playback, matching macOS `LyricsService.playbackContent`. */
object PrepareLyrics {
    const val MAX_LYRIC_BYTES = 1 shl 20

    private val TtmlRoot = Regex("^\\uFEFF?\\s*(?:(?:<\\?[\\s\\S]*?\\?>|<!--[\\s\\S]*?-->)\\s*)*<(?:[\\w.-]+:)?tt(?=[\\s/>])")

    /**
     * Explicit formats parse as declared. Untagged text with a TTML root goes to the TTML parser; other
     * untagged text is tried as LRC and shown as plain text when no timed span remains.
     *
     * @throws InvalidLyricsException for empty, oversized, malformed or untimed tagged lyrics.
     */
    operator fun invoke(lyric: Lyric): LyricsPlaybackContent {
        validate(lyric.content)
        if (lyric.format == LyricsFormat.PLAIN_TEXT) return LyricsPlaybackContent.Plain(lyric.content)
        val format = lyric.format ?: if (hasTtmlRoot(lyric.content)) LyricsFormat.TTML else LyricsFormat.LRC
        val parsed = try {
            parse(lyric.content, format)
        } catch (error: TtmlLyricsParser.ParseException) {
            throw InvalidLyricsException(error.message.orEmpty(), error)
        }
        val lines = parsed.lines.mapNotNull(::prepareTimedLine)
        if (lines.none { it.endTime > it.startTime }) {
            if (lyric.format == null && format == LyricsFormat.LRC) return LyricsPlaybackContent.Plain(lyric.content)
            throw InvalidLyricsException("no timed lyric lines")
        }
        val hasWordTiming = parsed.metadataValue("timingMode") == "Word"
        return LyricsPlaybackContent.Timed(LyricsTimeline(lines, format, hasWordTiming))
    }

    fun parse(content: String, format: LyricsFormat): LyricParseResult = when (format) {
        LyricsFormat.TTML -> TtmlLyricsParser.parse(content)
        LyricsFormat.LRC -> LrcLyricsParser.parse(content)
        LyricsFormat.PLAIN_TEXT -> LyricParseResult(emptyList(), emptyList())
    }

    fun hasTtmlRoot(content: String): Boolean = TtmlRoot.containsMatchIn(content)

    private fun validate(content: String) {
        if (content.isBlank() || content.encodeToByteArray().size > MAX_LYRIC_BYTES) {
            throw InvalidLyricsException("empty or oversized lyrics")
        }
    }

    private fun prepareTimedLine(line: LyricLine): LyricLine? {
        val words = line.words
        val first = words.indexOfFirst { !it.word.isBlank() }
        val last = words.indexOfLast { !it.word.isBlank() }
        if (first < 0) return null
        val kept = words.subList(first, last + 1).toMutableList()
        kept[0] = kept[0].copy(word = kept[0].word.trimStart())
        kept[kept.lastIndex] = kept.last().copy(word = kept.last().word.trimEnd())
        return line.copy(
            words = kept,
            romanizations = line.romanizations.map { romanization ->
                if (romanization.alignedWords.size == words.size) {
                    romanization.copy(alignedWords = romanization.alignedWords.subList(first, last + 1))
                } else {
                    romanization
                }
            },
            translatedLyric = line.translatedLyric.trim(),
        )
    }
}
