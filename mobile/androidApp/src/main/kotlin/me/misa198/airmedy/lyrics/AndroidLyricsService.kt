package me.misa198.airmedy.lyrics

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import me.misa198.airmedy.sync.AndroidLibrarySyncStore

internal data class LyricsSearchResult(
    val provider: String,
    val trackName: String,
    val artistName: String,
    val duration: Int,
    val lyric: Lyric,
)

internal class AndroidLyricsService(
    private val library: AndroidLibrarySyncStore,
    private val plugins: LyricsPluginService,
) {
    suspend fun fetch(trackId: String) {
        val query = library.lyricsTrack(trackId) ?: return
        val result = plugins.fetch(query) { candidate ->
            withContext(Dispatchers.Default) {
                try {
                    PrepareLyrics(candidate.toLyric())
                    true
                } catch (_: InvalidLyricsException) {
                    false
                }
            }
        }.firstOrNull() ?: return
        currentCoroutineContext().ensureActive()
        library.saveProviderLyrics(trackId, result.toLyric(), replace = false)
    }

    suspend fun search(trackId: String, title: String, artist: String): List<LyricsSearchResult> {
        if (title.isBlank()) return emptyList()
        val track = library.lyricsTrack(trackId) ?: LyricsPluginQuery("")
        return plugins.search(track.withSearchTerms(title, artist)).map { candidate ->
            LyricsSearchResult(
                candidate.providerName ?: candidate.provider,
                candidate.title,
                candidate.artist,
                candidate.durationSeconds,
                candidate.toLyric(),
            )
        }
    }
}

internal fun RawPluginLyric.toLyric() = Lyric(content, source, format, credit)

internal fun LyricsPluginQuery.withSearchTerms(title: String, artist: String): LyricsPluginQuery {
    val enteredTitle = title.trim()
    val enteredArtist = artist.trim()
    return copy(
        title = enteredTitle,
        artist = enteredArtist,
        isrc = isrc.takeIf { enteredTitle == this.title.trim() && enteredArtist == this.artist.trim() }.orEmpty(),
    )
}

internal fun trackLyricsQuery(
    title: String,
    artists: String,
    album: String,
    metadata: JsonObject?,
): LyricsPluginQuery {
    val firstArtist = (metadata?.get("artists") as? JsonArray)?.firstOrNull() as? JsonObject
    fun JsonObject?.text(key: String) = (this?.get(key) as? JsonPrimitive)?.contentOrNull.orEmpty()
    return LyricsPluginQuery(
        title = title,
        artist = firstArtist.text("name").ifBlank { artists.substringBefore(',').trim() },
        album = album,
        isrc = metadata.text("isrc").trim(),
        durationSeconds = metadata.text("duration").toDoubleOrNull()?.takeIf { it.isFinite() && it >= 0 }?.toInt() ?: 0,
    )
}
