package me.misa198.airmedy.ui.screens

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.job
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class LibraryDisplayPreferencesTest {
    @get:Rule val temporaryFolder = TemporaryFolder()

    @Test
    fun restoresSortsForEveryLibraryScreenIndependently() = runTest {
        val file = File(temporaryFolder.root, "library_albums.preferences_pb")
        val firstScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        try {
            val store = PreferenceDataStoreFactory.create(scope = firstScope) { file }
            store.edit {
                it[stringPreferencesKey("layout_mode")] = "grid"
                it[stringPreferencesKey("track_sort_option")] = "OriginalDate"
                it[booleanPreferencesKey("track_sort_descending")] = true
            }
            val preferences = LibraryDisplayPreferences(store)
            assertEquals(TrackSortOption.OriginalDate to SortOrder.Descending, preferences.trackSort.selection.first())
            assertEquals(AlbumSortOption.Name to SortOrder.Ascending, preferences.albumSort.selection.first())
            assertEquals(ArtistSortOption.Name to SortOrder.Ascending, preferences.artistSort.selection.first())
            assertEquals(GenreSortOption.Name to SortOrder.Ascending, preferences.genreSort.selection.first())
            assertEquals(ComposerSortOption.Name to SortOrder.Ascending, preferences.composerSort.selection.first())

            preferences.albumSort.setOption(AlbumSortOption.Year)
            preferences.artistSort.setOption(ArtistSortOption.DateAdded)
            preferences.artistSort.toggleOrder()
            preferences.genreSort.setOption(GenreSortOption.DateAdded)
            preferences.composerSort.setOption(ComposerSortOption.DateAdded)
            preferences.composerSort.toggleOrder()
        } finally {
            firstScope.coroutineContext.job.cancelAndJoin()
        }

        val secondScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        try {
            val reopened = LibraryDisplayPreferences(PreferenceDataStoreFactory.create(scope = secondScope) { file })
            assertEquals(TrackSortOption.OriginalDate to SortOrder.Descending, reopened.trackSort.selection.first())
            assertEquals(AlbumSortOption.Year to SortOrder.Ascending, reopened.albumSort.selection.first())
            assertEquals(ArtistSortOption.DateAdded to SortOrder.Descending, reopened.artistSort.selection.first())
            assertEquals(GenreSortOption.DateAdded to SortOrder.Ascending, reopened.genreSort.selection.first())
            assertEquals(ComposerSortOption.DateAdded to SortOrder.Descending, reopened.composerSort.selection.first())
            assertEquals(AlbumLayoutMode.Grid, reopened.layoutMode.first())
        } finally {
            secondScope.coroutineContext.job.cancelAndJoin()
        }
    }
}
