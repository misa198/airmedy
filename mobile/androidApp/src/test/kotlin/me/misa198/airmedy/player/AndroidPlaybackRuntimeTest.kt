package me.misa198.airmedy.player

import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import me.misa198.airmedy.sync.LibraryTrack

class AndroidPlaybackRuntimeTest {
    @Test
    fun `listening writes wait for recovery and drain if recovery fails`() = runTest {
        val write = ListeningWrite.QualifiedPlay("device", "track", 0L)
        val writes = Channel<ListeningWrite>(1)
        val recoveryStarted = CompletableDeferred<Unit>()
        val releaseRecovery = CompletableDeferred<Unit>()
        val events = mutableListOf<Any>()
        val writer = launch {
            drainPlaybackListeningWrites(
                writes,
                recover = {
                    recoveryStarted.complete(Unit)
                    releaseRecovery.await()
                    error("Recovery failed")
                },
                onRecoveryFailure = { events += it.message.orEmpty() },
                record = { events += it },
            )
        }
        recoveryStarted.await()
        writes.send(write)
        writes.close()
        assertTrue(events.isEmpty())

        releaseRecovery.complete(Unit)
        writer.join()
        assertEquals(listOf("Recovery failed", write), events)
    }

    @Test
    fun `cancelling listening recovery does not write or report a storage failure`() = runTest {
        val writes = Channel<ListeningWrite>(1)
        writes.send(ListeningWrite.QualifiedPlay("device", "track", 0L))
        writes.close()
        val writer = launch {
            drainPlaybackListeningWrites(
                writes,
                recover = { throw CancellationException("Service stopped") },
                onRecoveryFailure = { error("Unexpected recovery error: $it") },
                record = { error("Unexpected listening write: $it") },
            )
        }
        writer.join()
        assertTrue(writer.isCancelled)
    }

    @Test
    fun `keeps every artist from playback metadata`() {
        val metadata = Json.parseToJsonElement(
            """{"artists":[{"name":"Artist A"},{"name":"Artist B"}]}""",
        ) as JsonObject

        assertEquals("Artist A, Artist B", playbackArtistNames(metadata, "Artist A"))
    }

    @Test
    fun `resolves synced relative audio path under app files directory`() {
        val filesDir = File("/data/user/0/me.misa198.airmedy/files")

        assertEquals(
            File(filesDir, "library-sync/assets/audio-file").path,
            resolveSyncedAudioFile(filesDir, "library-sync/assets/audio-file")?.path,
        )
    }

    @Test
    fun `validates restored queue from one snapshot and existing audio files`() {
        val filesDir = File.createTempFile("airmedy-playback", "").apply {
            delete()
            mkdirs()
        }
        try {
            File(filesDir, "library-sync/assets/kept").apply {
                parentFile?.mkdirs()
                writeText("")
            }

            val available = availableSyncedTrackIds(
                filesDir = filesDir,
                tracks = listOf(
                    LibraryTrack(id = "kept", title = "Kept", artists = "Artist", audioPath = "library-sync/assets/kept"),
                    LibraryTrack(id = "missing-file", title = "Missing", artists = "Artist", audioPath = "library-sync/assets/missing"),
                    LibraryTrack(id = "not-requested", title = "Other", artists = "Artist", audioPath = "library-sync/assets/kept"),
                ),
                requestedTrackIds = setOf("kept", "missing-file", "removed-from-library"),
            )

            assertEquals(setOf("kept"), available)
        } finally {
            filesDir.deleteRecursively()
        }
    }
}
