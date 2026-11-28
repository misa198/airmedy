package me.misa198.airmedy.ui.screens

import me.misa198.airmedy.sync.LibraryAlbum
import me.misa198.airmedy.sync.LibraryTrack
import me.misa198.airmedy.sync.metadataObject
import me.misa198.airmedy.player.PlaybackQueueSnapshot
import me.misa198.airmedy.ui.components.collectionContextShowsAddToQueue
import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Locale

class AlbumDetailsViewModelTest {
    @Test
    fun detailsUseNumbersBeforeStableManifestFallback() {
        val state = AlbumDetailsUiState(
            albums = listOf(LibraryAlbum("album", "Album", "Artist")),
            tracks = listOf(
                LibraryTrack("missing", "Missing", "Artist", "Album", albumId = "album", syncOrder = 0),
                LibraryTrack("second", "Second", "Artist", "Album", albumId = "album", discNumber = 1, trackNumber = 2, syncOrder = 2),
                LibraryTrack("first", "First", "Artist", "Album", albumId = "album", discNumber = 1, trackNumber = 1, syncOrder = 1),
                LibraryTrack("other", "Other", "Artist", "Other", albumId = "other", trackNumber = 1),
            ),
        )

        val details = albumDetailsUiStateFor(state, "album")

        assertEquals("Album", details.album?.title)
        assertEquals(listOf("first", "second", "missing"), details.tracks.map { it.id })
    }

    @Test
    fun canonicalMetadataRemainsAvailableOutsideTheIndexedProjection() {
        val track = LibraryTrack("id", "Title", "Artist", metadataJson = "{\"isrc\":\"US-ABC-12-34567\"}")

        assertEquals("US-ABC-12-34567", track.metadataObject()?.get("isrc")?.toString()?.trim('"'))
    }

    @Test
    fun detailsReadAlbumIdFromCanonicalMetadataForPreMigrationTracks() {
        val state = AlbumDetailsUiState(
            albums = listOf(LibraryAlbum("album", "Album", "Artist")),
            tracks = listOf(LibraryTrack("legacy", "Legacy", "Artist", metadataJson = "{\"album\":{\"id\":\"album\"}}")),
        )

        assertEquals(listOf("legacy"), albumDetailsUiStateFor(state, "album").tracks.map { it.id })
    }

    @Test
    fun tappedAlbumTrackBuildsTheAlbumQueueAtItsPosition() {
        val tracks = listOf(
            LibraryTrack("one", "One", "Artist"),
            LibraryTrack("two", "Two", "Artist"),
        )

        val request = requireNotNull(albumPlaybackRequestFor(tracks, "two"))

        assertEquals(listOf("one", "two"), request.trackIds)
        assertEquals(1, request.startIndex)
    }

    @Test
    fun sumsNonNegativeTrackDurationsAndFormatsLikeDesktop() {
        val tracks = listOf(
            LibraryTrack("one", "One", "Artist", metadataJson = """{"duration":61}"""),
            LibraryTrack("two", "Two", "Artist", metadataJson = """{"duration":3660}"""),
            LibraryTrack("invalid", "Invalid", "Artist", metadataJson = """{"duration":-1}"""),
        )
        val total = albumTotalDurationSeconds(tracks)

        assertEquals(3721L, total)
        assertEquals("1:02:01", formatAlbumTotalDuration(total, Locale.US))
        assertEquals("0:00", formatAlbumTotalDuration(0L, Locale.US))
        assertEquals("0:59", formatAlbumTotalDuration(59L, Locale.US))
        assertEquals("2:01", formatAlbumTotalDuration(121L, Locale.US))
        assertEquals("59:59", formatAlbumTotalDuration(3599L, Locale.US))
        assertEquals("1:00:00", formatAlbumTotalDuration(3600L, Locale.US))
        assertEquals("24:00:01", formatAlbumTotalDuration(86401L, Locale.US))
    }

    @Test
    fun collectionQueueActionStaysAvailableUntilEveryTrackIsAlreadyQueued() {
        assertEquals(true, collectionContextShowsAddToQueue(emptyList(), PlaybackQueueSnapshot()))
        assertEquals(true, collectionContextShowsAddToQueue(listOf("one", "two"), PlaybackQueueSnapshot(activeTrackIds = listOf("one"))))
        assertEquals(false, collectionContextShowsAddToQueue(listOf("one", "two"), PlaybackQueueSnapshot(activeTrackIds = listOf("one", "two"))))
    }
}
