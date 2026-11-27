package me.misa198.airmedy.lyrics

sealed interface LyricsAuxiliaryTrackId {
    data class Language(val code: String) : LyricsAuxiliaryTrackId
    data class Untagged(val number: Int) : LyricsAuxiliaryTrackId
}

data class LyricsAuxiliaryChoices(
    val romanization: LyricsAuxiliaryTrackId? = null,
    val translation: LyricsAuxiliaryTrackId? = null,
)

/** Translation and romanization tracks offered for one timeline, keyed per group line. */
class LyricsAuxiliaryTracks(timeline: LyricsTimeline) {
    data class Line(
        val romanizations: Map<LyricsAuxiliaryTrackId, LyricAuxiliaryText> = emptyMap(),
        val translations: Map<LyricsAuxiliaryTrackId, String> = emptyMap(),
    ) {
        fun romanization(choices: LyricsAuxiliaryChoices): LyricAuxiliaryText? = choices.romanization?.let(romanizations::get)
        fun translation(choices: LyricsAuxiliaryChoices): String? = choices.translation?.let(translations::get)
    }

    val romanizations: List<LyricsAuxiliaryTrackId>
    val translations: List<LyricsAuxiliaryTrackId>
    val lines: List<List<Line>>

    init {
        val romanizationOptions = Options()
        val translationOptions = Options()
        lines = timeline.groups.map { group ->
            group.lines.map { line ->
                Line(
                    romanizations = romanizationOptions.collect(line.romanizations),
                    translations = translationOptions.collect(line.translations).mapValues { it.value.text },
                )
            }
        }
        romanizations = romanizationOptions.ids
        translations = translationOptions.ids
    }

    val isEmpty: Boolean get() = romanizations.isEmpty() && translations.isEmpty()

    fun hasSelection(choices: LyricsAuxiliaryChoices): Boolean =
        choices.romanization?.let(romanizations::contains) == true || choices.translation?.let(translations::contains) == true

    private class Options {
        val ids = mutableListOf<LyricsAuxiliaryTrackId>()
        private val seen = mutableSetOf<LyricsAuxiliaryTrackId>()

        fun collect(entries: List<LyricAuxiliaryText>): Map<LyricsAuxiliaryTrackId, LyricAuxiliaryText> {
            var untagged = 0
            val texts = linkedMapOf<LyricsAuxiliaryTrackId, LyricAuxiliaryText>()
            for (entry in entries) {
                val id = entry.language?.takeIf(String::isNotEmpty)?.let(LyricsAuxiliaryTrackId::Language)
                    ?: LyricsAuxiliaryTrackId.Untagged(++untagged)
                val text = entry.text.trim()
                if (text.isEmpty() || id in texts) continue
                texts[id] = entry.copy(text = text)
                if (seen.add(id)) ids += id
            }
            return texts
        }
    }
}
