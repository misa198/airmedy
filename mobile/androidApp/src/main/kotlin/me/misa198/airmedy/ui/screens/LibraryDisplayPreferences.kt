package me.misa198.airmedy.ui.screens

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

private val Context.libraryDisplayDataStore by preferencesDataStore(name = "library_albums")
private val AlbumLayoutModeKey = stringPreferencesKey("layout_mode")

internal class LibraryDisplayPreferences(private val store: DataStore<Preferences>) {
    constructor(context: Context) : this(context.applicationContext.libraryDisplayDataStore)

    val layoutMode = store.data.map { preferences ->
        AlbumLayoutMode.fromStorage(preferences[AlbumLayoutModeKey])
    }.distinctUntilChanged()

    val trackSort = LibrarySortPreferences(store, "track", TrackSortOption.entries, TrackSortOption.Name)
    val albumSort = LibrarySortPreferences(store, "album", AlbumSortOption.entries, AlbumSortOption.Name)
    val artistSort = LibrarySortPreferences(store, "artist", ArtistSortOption.entries, ArtistSortOption.Name)
    val genreSort = LibrarySortPreferences(store, "genre", GenreSortOption.entries, GenreSortOption.Name)
    val composerSort = LibrarySortPreferences(store, "composer", ComposerSortOption.entries, ComposerSortOption.Name)

    suspend fun setLayoutMode(layoutMode: AlbumLayoutMode) {
        store.edit { it[AlbumLayoutModeKey] = layoutMode.storageValue }
    }
}

internal class LibrarySortPreferences<T : Enum<T>>(
    private val store: DataStore<Preferences>,
    section: String,
    options: List<T>,
    defaultOption: T,
) {
    private val optionKey = stringPreferencesKey("${section}_sort_option")
    private val descendingKey = booleanPreferencesKey("${section}_sort_descending")

    val selection = store.data.map { preferences ->
        val option = options.firstOrNull { it.name == preferences[optionKey] } ?: defaultOption
        val order = if (preferences[descendingKey] == true) SortOrder.Descending else SortOrder.Ascending
        option to order
    }.distinctUntilChanged()

    suspend fun setOption(option: T) {
        store.edit { it[optionKey] = option.name }
    }

    suspend fun toggleOrder() {
        store.edit { it[descendingKey] = it[descendingKey] != true }
    }
}
