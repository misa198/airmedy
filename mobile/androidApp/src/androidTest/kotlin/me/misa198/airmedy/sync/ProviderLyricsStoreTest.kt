package me.misa198.airmedy.sync

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import me.misa198.airmedy.lyrics.AndroidLyricsService
import me.misa198.airmedy.lyrics.Lyric
import me.misa198.airmedy.lyrics.LyricsFormat
import me.misa198.airmedy.lyrics.LyricsPluginInfo
import me.misa198.airmedy.lyrics.LyricsPluginInspection
import me.misa198.airmedy.lyrics.LyricsPluginPreferences
import me.misa198.airmedy.lyrics.LyricsPluginService
import me.misa198.airmedy.lyrics.LyricsPluginSettings
import me.misa198.airmedy.lyrics.LyricsPluginStatus
import me.misa198.airmedy.lyrics.LyricsPluginStore
import me.misa198.airmedy.lyrics.RawPluginLyric
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ProviderLyricsStoreTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Test
    fun opensV12AndPreservesLegacyLyrics() {
        val name = "lyrics-migration-${UUID.randomUUID()}.db"
        fun open() = Room.databaseBuilder(context, SyncDatabase::class.java, name)
            .addMigrations(SyncDatabase.Migration12To13, SyncDatabase.Migration13To14)
            .build()
        try {
            open().useDatabase { room ->
                val database = room.openHelper.writableDatabase
                database.execSQL("DROP TABLE provider_lyrics")
                database.execSQL("CREATE TABLE provider_lyrics (trackId TEXT NOT NULL PRIMARY KEY, content TEXT NOT NULL, source TEXT NOT NULL)")
                database.execSQL("INSERT INTO provider_lyrics VALUES ('track', 'Old lyrics', 'lrclib-plain')")
                database.execSQL("DROP TABLE sync_plans")
                database.execSQL("CREATE TABLE sync_plans (planId TEXT NOT NULL, desktopId TEXT NOT NULL, manifestJson TEXT NOT NULL, state TEXT NOT NULL, active INTEGER NOT NULL, PRIMARY KEY(planId))")
                database.version = 12
            }
            open().useDatabase { room ->
                runBlocking {
                    val library = AndroidLibrarySyncStore(room, context.cacheDir)
                    assertEquals(Lyric("Old lyrics", "lrclib-plain"), library.providerLyrics("track").first())
                }
            }
        } finally {
            context.deleteDatabase(name)
        }
    }

    @Test
    fun lookupCancellationAndManualSelectionProtectTheCache() = runBlocking {
        Room.inMemoryDatabaseBuilder(context, SyncDatabase::class.java).build().useDatabase { room ->
            val dao = room.syncDao()
            dao.insertPlan(SyncPlanEntity("plan", "desktop", "{}", "committed", true))
            dao.insertTracks(listOf(SyncTrackEntity(
                planId = "plan", trackId = "track", title = "Song", artists = "Artist",
                artworkKey = null, rawJson = "{}",
            )))
            val library = AndroidLibrarySyncStore(room, context.cacheDir)
            val manual = Lyric(
                """<tt><body><div><p begin="1s" end="2s">Chosen</p></div></body></tt>""",
                "lrc-red-ttml", LyricsFormat.TTML, "[lrc.red](https://lrc.red)",
            )
            var started = CompletableDeferred<Unit>()
            var finish = CompletableDeferred<Unit>()
            val store = object : LyricsPluginStore {
                override suspend fun inspect(id: String) = LyricsPluginInspection(
                    LyricsPluginInfo(id, id, true, LyricsPluginStatus.Ready, listOf(LyricsFormat.PLAIN_TEXT)),
                ) { _, _ ->
                    started.complete(Unit)
                    finish.await()
                    listOf(RawPluginLyric(LyricsFormat.PLAIN_TEXT, id, "Song", "Artist", 0, "Automatic lyrics"))
                }
                override suspend fun install(archive: ByteArray): String = error("Unexpected install")
                override suspend fun remove(id: String) = error("Unexpected remove")
            }
            val settings = object : LyricsPluginSettings {
                override suspend fun read() = LyricsPluginPreferences().let { defaults ->
                    defaults.copy(providers = defaults.providers.map { it.copy(enabled = it.id == "lrclib") })
                }
                override suspend fun save(preferences: LyricsPluginPreferences) = error("Unexpected settings write")
            }
            val service = AndroidLyricsService(library, LyricsPluginService(store, settings))

            val cancelled = async { service.fetch("track") }
            withTimeout(5_000) { started.await() }
            cancelled.cancelAndJoin()
            assertNull(library.providerLyrics("track").first())

            started = CompletableDeferred()
            finish = CompletableDeferred()
            val inFlight = async { service.fetch("track") }
            withTimeout(5_000) { started.await() }
            library.saveProviderLyrics("track", manual)
            finish.complete(Unit)
            inFlight.await()
            assertEquals(manual, library.providerLyrics("track").first())

            library.saveProviderLyrics("removed", manual, replace = false)
            assertNull(library.providerLyrics("removed").first())
        }
    }
    private inline fun SyncDatabase.useDatabase(block: (SyncDatabase) -> Unit) {
        try {
            block(this)
        } finally {
            close()
        }
    }
}
