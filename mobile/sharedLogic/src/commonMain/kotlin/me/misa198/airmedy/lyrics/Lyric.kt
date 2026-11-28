package me.misa198.airmedy.lyrics

/** Selected lyric text with its explicit format; `null` format means untagged embedded or provider text. */
data class Lyric(
    val content: String,
    val source: String,
    val format: LyricsFormat? = null,
    val credit: String = "",
)

data class LyricParseResult(
    val lines: List<LyricLine>,
    /** `[key, values]` pairs in source order. */
    val metadata: List<LyricMetadataEntry>,
) {
    /** Distinct translation languages in first-seen order; untagged entries are not listed. */
    val translationLanguages: List<String> get() = languages(lines.map(LyricLine::translations))

    /** Distinct romanization languages in first-seen order; untagged entries are not listed. */
    val romanizationLanguages: List<String> get() = languages(lines.map(LyricLine::romanizations))

    fun metadataValue(key: String): String? = metadata.firstOrNull { it.key == key }?.values?.firstOrNull()

    private fun languages(groups: List<List<LyricAuxiliaryText>>): List<String> =
        groups.flatten().mapNotNull(LyricAuxiliaryText::language).distinct()
}

data class LyricMetadataEntry(val key: String, val values: List<String>)

data class LyricLine(
    /** Line-synced formats store the whole line as one word. */
    val words: List<LyricWord> = emptyList(),
    /** First translation's text. */
    val translatedLyric: String = "",
    /** First romanization's text when it has no word timing. */
    val romanLyric: String = "",
    /** Every translation of this line, in document order. */
    val translations: List<LyricAuxiliaryText> = emptyList(),
    /** Every romanization of this line, in document order. */
    val romanizations: List<LyricAuxiliaryText> = emptyList(),
    val isBG: Boolean = false,
    val isDuet: Boolean = false,
    /** Not always the first word's start time. */
    val startTime: Int = 0,
    /** Not always the last word's end time. */
    val endTime: Int = 0,
) {
    val text: String get() = words.joinToString("") { it.word }

    val displayRomanization: String
        get() = romanLyric.ifEmpty { romanizations.firstOrNull { it.text.isNotEmpty() }?.text.orEmpty() }
}

data class LyricWord(
    val startTime: Int,
    val endTime: Int,
    val word: String,
    /** Aligned text from the first word-timed romanization; empty otherwise. */
    val romanWord: String = "",
    val obscene: Boolean = false,
    val emptyBeat: Int? = null,
    val ruby: List<LyricRuby> = emptyList(),
)

data class LyricRuby(val startTime: Int, val endTime: Int, val word: String)

/** One translation or romanization of a line. */
data class LyricAuxiliaryText(
    /** BCP-47 code when the format declares one (TTML); `null` for LRC. */
    val language: String?,
    val text: String,
    /** The auxiliary track's own word timing; empty for line-level content. */
    val words: List<LyricWord> = emptyList(),
    /**
     * Romanization only: text aligned to each of the line's `words` (same count, empty string when nothing
     * matched). Empty for translations and line-level romanizations.
     */
    val alignedWords: List<String> = emptyList(),
)
