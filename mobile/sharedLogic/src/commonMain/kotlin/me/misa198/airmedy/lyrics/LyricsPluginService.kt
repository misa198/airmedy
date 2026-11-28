package me.misa198.airmedy.lyrics

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable

@Serializable
enum class LyricsFormat { TTML, LRC, PLAIN_TEXT }

@Serializable
data class LyricsProviderPreference(val id: String, val enabled: Boolean)

@Serializable
data class LyricsPluginPreferences(
    val providers: List<LyricsProviderPreference> = bundledIds.map { LyricsProviderPreference(it, true) },
    val formats: List<LyricsFormat> = LyricsFormat.entries,
    val disabledFormats: Set<LyricsFormat> = emptySet(),
) {
    fun validate() {
        val ids = providers.map { it.id }
        require(ids.all(::validLyricsPluginId) && ids.toSet().size == ids.size) { "Invalid or duplicate lyrics provider ID" }
        require(ids.containsAll(bundledIds)) { "Bundled lyrics providers are required" }
        require(formats.size == LyricsFormat.entries.size && formats.containsAll(LyricsFormat.entries)) {
            "All lyrics formats are required"
        }
    }

    fun completeFormats(): LyricsPluginPreferences = copy(formats = (formats + LyricsFormat.entries).distinct())

    companion object {
        val bundledIds: List<String> = listOf("lrc-red", "lrclib")
    }
}

private val PluginId = Regex("[a-z0-9][a-z0-9_-]{0,63}")
fun validLyricsPluginId(id: String): Boolean = PluginId.matches(id)

enum class LyricsPluginStatus { Ready, Missing, Invalid }

data class LyricsPluginInfo(
    val id: String,
    val name: String,
    val bundled: Boolean,
    val status: LyricsPluginStatus,
    val formats: List<LyricsFormat> = emptyList(),
    val error: String? = null,
)

data class LyricsPluginQuery(
    val title: String,
    val artist: String = "",
    val album: String = "",
    val isrc: String = "",
    val durationSeconds: Int = 0,
)

data class RawPluginLyric(
    val format: LyricsFormat,
    val provider: String,
    val title: String,
    val artist: String,
    val durationSeconds: Int,
    val content: String,
    val id: String = "",
    val credit: String = "",
    val providerName: String? = null,
) {
    val source: String get() = provider + when (format) {
        LyricsFormat.TTML -> "-ttml"
        LyricsFormat.LRC -> "-synced"
        LyricsFormat.PLAIN_TEXT -> "-plain"
    }
}

fun interface LyricsPluginProvider {
    suspend fun lookup(query: LyricsPluginQuery, fetch: Boolean): List<RawPluginLyric>
}

data class LyricsPluginInspection(val info: LyricsPluginInfo, val provider: LyricsPluginProvider? = null)

interface LyricsPluginStore {
    suspend fun inspect(id: String): LyricsPluginInspection
    suspend fun install(archive: ByteArray): String
    suspend fun remove(id: String)
}

interface LyricsPluginSettings {
    suspend fun read(): LyricsPluginPreferences
    suspend fun save(preferences: LyricsPluginPreferences)
}

class LyricsPluginException(message: String, cause: Throwable? = null) : Exception(message, cause)

class LyricsPluginService(
    private val store: LyricsPluginStore,
    private val settings: LyricsPluginSettings,
    private val budgetMillis: Long = 34_000L,
    private val providerTimeoutMillis: Long = 12_000L,
) {
    private val management = Mutex()

    suspend fun preferences(): LyricsPluginPreferences = management.withLock { settings.read() }

    suspend fun list(): List<LyricsPluginInfo> = management.withLock {
        settings.read().providers.map { store.inspect(it.id).info }
    }

    suspend fun updatePreferences(preferences: LyricsPluginPreferences) {
        updatePreferences { preferences }
    }

    suspend fun updatePreferences(update: (LyricsPluginPreferences) -> LyricsPluginPreferences): LyricsPluginPreferences = management.withLock {
        val preferences = update(settings.read())
        preferences.validate()
        settings.save(preferences)
        preferences
    }

    suspend fun install(archive: ByteArray): String = management.withLock {
        val preferences = settings.read()
        currentCoroutineContext().ensureActive()
        // Finish publishing the files and preference together if the caller leaves.
        withContext(NonCancellable) {
            val id = store.install(archive)
            if (preferences.providers.none { it.id == id }) {
                try {
                    settings.save(preferences.copy(providers = preferences.providers + LyricsProviderPreference(id, true)))
                } catch (failure: Exception) {
                    try {
                        store.remove(id)
                    } catch (cleanup: Exception) {
                        failure.addSuppressed(cleanup)
                    }
                    throw LyricsPluginException("Save installed plugin: ${failure.message}", failure)
                }
            }
            id
        }
    }

    suspend fun remove(id: String) = management.withLock {
        val preferences = settings.read()
        currentCoroutineContext().ensureActive()
        withContext(NonCancellable) {
            store.remove(id)
            settings.save(preferences.copy(providers = preferences.providers.filterNot { it.id == id }))
        }
    }

    suspend fun fetch(
        query: LyricsPluginQuery,
        accepts: suspend (RawPluginLyric) -> Boolean = { true },
    ): List<RawPluginLyric> = lookup(query, fetch = true, accepts)
    suspend fun search(query: LyricsPluginQuery): List<RawPluginLyric> = lookup(query, fetch = false)

    private data class Job(val info: LyricsPluginInfo, val provider: LyricsPluginProvider)
    private data class Response(val index: Int, val lyrics: List<RawPluginLyric>, val failure: Exception? = null)

    private suspend fun lookup(
        query: LyricsPluginQuery,
        fetch: Boolean,
        accepts: suspend (RawPluginLyric) -> Boolean = { true },
    ): List<RawPluginLyric> {
        var preferences: LyricsPluginPreferences? = null
        val failures = mutableListOf<String>()
        val results = mutableListOf<RawPluginLyric>()
        val finished = withTimeoutOrNull(budgetMillis) {
            val saved = preferences()
            preferences = saved
            if (saved.disabledFormats.containsAll(LyricsFormat.entries)) return@withTimeoutOrNull true
            val jobs = saved.providers.filter { it.enabled }.mapNotNull { preference ->
                val inspection = store.inspect(preference.id)
                val provider = inspection.provider
                if (provider == null) {
                    failures += "${preference.id}: ${inspection.info.error ?: "Plugin unavailable"}"
                    null
                } else if (inspection.info.formats.any { it !in saved.disabledFormats }) {
                    Job(inspection.info, provider)
                } else {
                    null
                }
            }
            collect(jobs, saved, query, fetch, results, failures, accepts)
            true
        }
        if (finished == null) failures += "Lyrics lookup timed out"
        currentCoroutineContext().ensureActive()
        if (results.isEmpty()) {
            if (failures.isNotEmpty()) throw LyricsPluginException(failures.joinToString("\n"))
            return emptyList()
        }

        val latest = if (fetch) null else try {
            preferences()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
        return results.sortedWith(ranking(latest ?: checkNotNull(preferences)))
    }

    private suspend fun collect(
        jobs: List<Job>,
        preferences: LyricsPluginPreferences,
        query: LyricsPluginQuery,
        fetch: Boolean,
        results: MutableList<RawPluginLyric>,
        failures: MutableList<String>,
        accepts: suspend (RawPluginLyric) -> Boolean,
    ) = coroutineScope {
        val responses = Channel<Response>(3)
        val running = mutableMapOf<Int, kotlinx.coroutines.Job>()
        val compare = ranking(preferences)
        var next = 0
        try {
            while (next < jobs.size || running.isNotEmpty()) {
                while (running.size < 3 && next < jobs.size) {
                    val index = next++
                    val job = jobs[index]
                    running[index] = launch {
                        val response = try {
                            val lyrics = withTimeoutOrNull(providerTimeoutMillis) { job.provider.lookup(query, fetch) }
                                ?: throw LyricsPluginException("Plugin timed out")
                            Response(index, lyrics)
                        } catch (cancelled: CancellationException) {
                            currentCoroutineContext().ensureActive()
                            Response(index, emptyList(), cancelled)
                        } catch (failure: Exception) {
                            Response(index, emptyList(), failure)
                        }
                        responses.send(response)
                    }
                }
                val response = responses.receive()
                running.remove(response.index)
                val info = jobs[response.index].info
                response.failure?.let { failures += "${info.id}: ${it.message}" }
                for (variant in response.lyrics) {
                    if (variant.format in preferences.disabledFormats) continue
                    val lyric = variant.copy(provider = info.id, providerName = if (fetch) null else info.name)
                    if (accepts(lyric)) results += lyric
                }
                if (fetch && results.isNotEmpty()) {
                    val best = results.minWith(compare)
                    val bestProvider = jobs.indexOfFirst { it.info.id == best.provider }
                    val bestFormat = preferences.formats.indexOf(best.format)
                    val canImprove = (running.keys.asSequence() + (next until jobs.size).asSequence()).any { index ->
                        jobs[index].info.formats.any { format ->
                            val rank = preferences.formats.indexOf(format)
                            format !in preferences.disabledFormats &&
                                (rank < bestFormat || (rank == bestFormat && index < bestProvider))
                        }
                    }
                    if (!canImprove) break
                }
            }
        } finally {
            running.values.forEach { it.cancel() }
        }
    }

    private fun ranking(preferences: LyricsPluginPreferences): Comparator<RawPluginLyric> {
        val formats = preferences.formats.withIndex().associate { it.value to it.index }
        val providers = preferences.providers.withIndex().associate { it.value.id to it.index }
        return compareBy({ formats[it.format] ?: Int.MAX_VALUE }, { providers[it.provider] ?: Int.MAX_VALUE })
    }
}
