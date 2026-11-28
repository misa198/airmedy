package me.misa198.airmedy.lyrics

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.nio.file.Files
import java.util.UUID
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LyricsPluginInstallationIdTest {
    @Test
    fun bundledPluginsShareAnIdInAndroidAppStorage(): Unit = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val root = Files.createTempDirectory(context.cacheDir.toPath(), "lyrics-plugins")
        try {
            val runtime = LuaPluginRuntime()
            fun store() = AndroidLyricsPluginStore(root, { context.assets.open("lyrics-plugins/$it") }, runtime)

            val inspections = LyricsPluginPreferences.bundledIds.map { id -> async { store().inspect(id) } }
            for (pending in inspections) {
                val info = pending.await().info
                assertEquals(info.error, LyricsPluginStatus.Ready, info.status)
            }

            val idPath = root.resolve(".installation-id")
            val installationId = Files.readString(idPath)
            assertEquals(installationId, UUID.fromString(installationId).toString())
            assertEquals(LyricsPluginStatus.Ready, store().inspect("lrc-red").info.status)
            assertEquals(installationId, Files.readString(idPath))
        } finally {
            root.toFile().deleteRecursively()
        }
    }
}
