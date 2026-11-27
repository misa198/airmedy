package me.misa198.airmedy.lyrics

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class LyricsPluginServiceTest {
    @Test
    fun managesInstallationAndKeepsExistingPreferencesOnReinstall() = runTest {
        val settings = Settings()
        val store = Store()
        val service = LyricsPluginService(store, settings)

        assertEquals(listOf("lrc-red", "lrclib"), service.list().map { it.id })
        assertEquals(listOf(LyricsFormat.TTML, LyricsFormat.LRC, LyricsFormat.PLAIN_TEXT), service.preferences().formats)
        service.install(byteArrayOf())
        assertEquals(LyricsProviderPreference("custom", true), settings.value.providers.last())
        service.updatePreferences(settings.value.copy(
            providers = listOf(LyricsProviderPreference("custom", false)) + settings.value.providers.dropLast(1),
        ))

        store.installed = false
        assertEquals(LyricsPluginStatus.Missing, service.list().first().status)
        service.install(byteArrayOf())
        assertEquals(LyricsProviderPreference("custom", false), service.preferences().providers.first())
        service.remove("custom")
        assertEquals(LyricsPluginPreferences(), service.preferences())
        assertFalse(store.installed)
    }

    @Test
    fun rollsBackFailedInstallAndKeepsMissingEntryWhenRemoveCannotSave() = runTest {
        val settings = Settings()
        val store = Store()
        val service = LyricsPluginService(store, settings)
        settings.failSave = true
        assertFailsWith<LyricsPluginException> { service.install(byteArrayOf()) }
        assertFalse(store.installed)
        assertEquals(LyricsPluginPreferences(), settings.value)

        settings.failSave = false
        service.install(byteArrayOf())
        settings.failSave = true
        assertFailsWith<LyricsPluginException> { service.remove("custom") }
        assertEquals(LyricsPluginStatus.Missing, service.list().last().status)
        assertFailsWith<IllegalArgumentException> { service.updatePreferences(LyricsPluginPreferences(formats = emptyList())) }
    }

    @Test
    fun formatWinsBeforeProviderAndFetchCancelsAProviderThatCannotImprove() = runTest {
        val store = Store(
            mapOf(
                "lrc-red" to provider(LyricsFormat.LRC) { lyric(LyricsFormat.LRC) },
                "lrclib" to provider(LyricsFormat.TTML) { delay(20); lyric(LyricsFormat.TTML) },
                "other" to provider(LyricsFormat.TTML) { awaitCancellation() },
            ),
        )
        val service = LyricsPluginService(store, Settings(withOther()), budgetMillis = 500)
        val found = service.fetch(LyricsPluginQuery("Song"))
        assertEquals(listOf("lrclib-ttml", "lrc-red-synced"), found.map { it.source })
        assertEquals(20L, testScheduler.currentTime)
    }

    @Test
    fun rejectedTtmlDoesNotCancelValidLrcAndSearchKeepsResultsAfterProviderFailure() = runTest {
        val store = Store(mapOf(
            "lrc-red" to provider(LyricsFormat.TTML) { lyric(LyricsFormat.TTML) },
            "lrclib" to provider(LyricsFormat.LRC) { delay(20); lyric(LyricsFormat.LRC) },
            "other" to provider(LyricsFormat.TTML) { throw LyricsPluginException("Offline") },
        ))
        val service = LyricsPluginService(store, Settings(withOther()))
        val query = LyricsPluginQuery("Song")
        val result = service.fetch(query) { it.format == LyricsFormat.LRC }
        assertEquals(listOf("lrclib-synced"), result.map { it.source })
        assertEquals(listOf("lrc-red-ttml", "lrclib-synced"), service.search(query).map { it.source })
    }

    @Test
    fun preservesLegacyFormatOrderAndDefaultsToAllEnabled() {
        val legacy = """{"formats":["LRC","TTML","PLAIN_TEXT"]}"""
        val preferences = Json.decodeFromString<LyricsPluginPreferences>(legacy)
        assertEquals(listOf(LyricsFormat.LRC, LyricsFormat.TTML, LyricsFormat.PLAIN_TEXT), preferences.formats)
        assertTrue(preferences.disabledFormats.isEmpty())

        val updated = preferences.copy(disabledFormats = setOf(LyricsFormat.TTML))
        assertEquals(updated, Json.decodeFromString<LyricsPluginPreferences>(Json.encodeToString(updated)))
    }

    @Test
    fun excludesDisabledProvidersAndFormatsWithoutLosingTheirOrder() = runTest {
        val settings = Settings(withOther())
        val store = Store(mapOf(
            "lrc-red" to provider(LyricsFormat.TTML) { error("Disabled format must not trigger lookup") },
            "lrclib" to provider(LyricsFormat.LRC) { lyric(LyricsFormat.TTML) + lyric(LyricsFormat.LRC) },
            "other" to provider(LyricsFormat.LRC) { error("Disabled provider must not trigger lookup") },
        ))
        val service = LyricsPluginService(store, settings)
        val formats = listOf(LyricsFormat.LRC, LyricsFormat.PLAIN_TEXT, LyricsFormat.TTML)
        service.updatePreferences {
            it.copy(
                providers = it.providers.map { provider -> provider.copy(enabled = provider.id != "other") },
                formats = formats,
                disabledFormats = setOf(LyricsFormat.TTML),
            )
        }
        val query = LyricsPluginQuery("Song")
        assertEquals(listOf("lrclib-synced"), service.fetch(query).map { it.source })
        assertEquals(listOf("lrclib-synced"), service.search(query).map { it.source })

        service.updatePreferences { it.copy(disabledFormats = LyricsFormat.entries.toSet()) }
        assertEquals(emptyList(), service.fetch(query))
        assertEquals(emptyList(), service.search(query))
        assertEquals(formats, service.preferences().formats)
    }

    @Test
    fun searchReadsLatestPrioritiesAndKeepsOrderWithinEachProvider() = runTest {
        val settings = Settings()
        val store = Store(mapOf(
            "lrc-red" to provider(LyricsFormat.TTML) { lyric(LyricsFormat.TTML) },
            "lrclib" to provider(LyricsFormat.LRC) { delay(20); listOf("1", "2").map { lyric(LyricsFormat.LRC, it).single() } },
        ))
        val service = LyricsPluginService(store, settings)
        val search = async { service.search(LyricsPluginQuery("Song")) }
        delay(10)
        service.updatePreferences(settings.value.copy(formats = listOf(LyricsFormat.LRC, LyricsFormat.TTML, LyricsFormat.PLAIN_TEXT)))
        assertEquals(listOf("lrclib", "lrclib", "lrc-red"), search.await().map { it.providerName })
        assertEquals(listOf("1", "2", ""), search.await().map { it.id })
    }

    @Test
    fun budgetReturnsFallbackButCallerCancellationDiscardsIt() = runTest {
        var started = CompletableDeferred<Unit>()
        val store = Store(mapOf(
            "lrc-red" to provider(LyricsFormat.TTML) { started.complete(Unit); awaitCancellation() },
            "lrclib" to provider(LyricsFormat.LRC) { lyric(LyricsFormat.LRC) },
        ))
        val service = LyricsPluginService(store, Settings(), budgetMillis = 50)
        assertEquals("lrclib", service.fetch(LyricsPluginQuery("Song")).single().provider)

        started = CompletableDeferred()
        val fetch = async { service.fetch(LyricsPluginQuery("Song")) }
        started.await()
        fetch.cancel()
        assertFailsWith<CancellationException> { fetch.await() }
    }

    @Test
    fun capsConcurrencyAndDistinguishesErrorsFromMisses() = runTest {
        var active = 0
        var peak = 0
        val ids = LyricsPluginPreferences.bundledIds + listOf("one", "two")
        val implementations = ids.associateWith { id ->
            provider(LyricsFormat.LRC) {
                active++
                peak = maxOf(peak, active)
                try {
                    delay(10)
                    if (id == "one") throw LyricsPluginException("Failed request")
                    emptyList()
                } finally {
                    active--
                }
            }
        }
        val settings = Settings(LyricsPluginPreferences(ids.map { LyricsProviderPreference(it, true) }))
        val service = LyricsPluginService(Store(implementations), settings)
        assertTrue(assertFailsWith<LyricsPluginException> {
            service.search(LyricsPluginQuery("Song"))
        }.message.orEmpty().contains("one: Failed request"))
        assertEquals(3, peak)
        service.updatePreferences(settings.value.copy(providers = settings.value.providers.filterNot { it.id == "one" }))
        assertEquals(emptyList(), service.search(LyricsPluginQuery("Song")))
    }

    private fun withOther() =
        LyricsPluginPreferences(LyricsPluginPreferences().providers + LyricsProviderPreference("other", true))

    private fun lyric(format: LyricsFormat, id: String = "") =
        listOf(RawPluginLyric(format, "", "Song", "", 0, "Lyric", id = id))

    private fun provider(format: LyricsFormat, lyrics: suspend () -> List<RawPluginLyric>) =
        format to LyricsPluginProvider { _, _ -> lyrics() }

    private class Settings(var value: LyricsPluginPreferences = LyricsPluginPreferences()) : LyricsPluginSettings {
        var failSave = false
        override suspend fun read() = value
        override suspend fun save(preferences: LyricsPluginPreferences) {
            if (failSave) throw LyricsPluginException("Save failed")
            value = preferences
        }
    }

    private class Store(
        val providers: Map<String, Pair<LyricsFormat, LyricsPluginProvider>> = emptyMap(),
    ) : LyricsPluginStore {
        var installed = false

        override suspend fun inspect(id: String): LyricsPluginInspection {
            val bundled = id in LyricsPluginPreferences.bundledIds
            val implementation = providers[id]
            val status = if (bundled || installed || implementation != null) LyricsPluginStatus.Ready else LyricsPluginStatus.Missing
            return LyricsPluginInspection(
                LyricsPluginInfo(id, id, bundled, status, listOfNotNull(implementation?.first)),
                implementation?.second ?: LyricsPluginProvider { _, _ -> emptyList() },
            )
        }

        override suspend fun install(archive: ByteArray): String {
            check(!installed)
            installed = true
            return "custom"
        }

        override suspend fun remove(id: String) {
            installed = false
        }
    }
}
