package me.misa198.airmedy.interop

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import me.misa198.airmedy.lyrics.InvalidLyricsException
import me.misa198.airmedy.lyrics.Lyric
import me.misa198.airmedy.lyrics.LyricsFormat
import me.misa198.airmedy.lyrics.LyricsPlaybackContent
import me.misa198.airmedy.lyrics.formatLyricsSource
import me.misa198.airmedy.lyrics.LyricsPluginQuery
import me.misa198.airmedy.lyrics.LyricsPluginService
import me.misa198.airmedy.lyrics.PrepareLyrics
import me.misa198.airmedy.lyrics.RawPluginLyric

/**
 * Lyrics plugin entry points for Swift that need Kotlin lambdas or enum lookups. The rules stay in
 * [LyricsPluginService] and [PrepareLyrics]; this only adapts their shapes.
 */
object IosLyricsPlugins {
    /** The plugin format named by a manifest or Lua result, or null when unknown. */
    fun format(name: String): LyricsFormat? = LyricsFormat.entries.firstOrNull { it.name == name }

    /** The lyric a provider variant becomes once chosen, with its explicit format and credit. */
    fun lyric(raw: RawPluginLyric): Lyric = Lyric(raw.content, raw.source, raw.format, raw.credit)

    /**
     * Playback content through the shared [PrepareLyrics]. Declared as throwing so Swift receives
     * [InvalidLyricsException] as an error instead of terminating.
     */
    @Throws(Exception::class)
    fun prepare(lyric: Lyric): LyricsPlaybackContent = PrepareLyrics(lyric)

    /** Source text for the Find Lyrics editor; TTML is indented, other formats stay unchanged. */
    fun sourceText(lyric: Lyric): String = formatLyricsSource(lyric)

    /**
     * The best variant for automatic playback lookup, as Android's `AndroidLyricsService.fetch`:
     * a variant counts only when the shared parser can prepare it.
     */
    @Throws(Exception::class)
    suspend fun fetch(service: LyricsPluginService, query: LyricsPluginQuery): RawPluginLyric? =
        service.fetch(query) { candidate ->
            withContext(Dispatchers.Default) {
                try {
                    PrepareLyrics(lyric(candidate))
                    true
                } catch (_: InvalidLyricsException) {
                    false
                }
            }
        }.firstOrNull()
}
