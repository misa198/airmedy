package me.misa198.airmedy.ui.screens

import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import android.util.Log
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import me.misa198.airmedy.R
import me.misa198.airmedy.sync.AndroidLibrarySyncStore
import me.misa198.airmedy.player.PlaybackController
import me.misa198.airmedy.player.PlaybackRequest
import me.misa198.airmedy.player.PlaybackLogTag
import me.misa198.airmedy.player.MaxPlaybackQueueSize
import me.misa198.airmedy.sync.LibraryTrack
import me.misa198.airmedy.ui.libraryAlphabeticalComparator
import java.time.Instant
import kotlin.random.Random

enum class TrackSortOption(@StringRes val labelRes: Int) {
    Name(R.string.sort_name),
    Artist(R.string.sort_artist),
    Duration(R.string.track_info_duration),
    Album(R.string.sort_album),
    Year(R.string.track_info_year),
    ReleaseDate(R.string.sort_release_date),
    OriginalDate(R.string.sort_original_date),
    PlayCount(R.string.sort_play_count),
    DiscNumber(R.string.sort_disc_number),
    TrackNumber(R.string.sort_track_number),
    AlbumArtist(R.string.sort_album_artist),
    Composer(R.string.track_info_composer),
    DateAdded(R.string.sort_date_added),
}

enum class SortOrder {
    Ascending,
    Descending,
}

data class LibraryTracksUiState(
    val isLoaded: Boolean = true,
    val tracks: List<LibraryTrack> = emptyList(),
    val recentTracks: List<LibraryTrack> = emptyList(),
    val filterQuery: String = "",
    val sortOption: TrackSortOption = TrackSortOption.Name,
    val sortOrder: SortOrder = SortOrder.Ascending,
)

data class HomeUiState(
    val isLoaded: Boolean = false,
    val keepListeningTracks: List<LibraryTrack> = emptyList(),
    val mostPlayedTracks: List<LibraryTrack> = emptyList(),
    val forgottenTracks: List<LibraryTrack> = emptyList(),
)

internal class LibraryTracksViewModel(
    syncStore: AndroidLibrarySyncStore,
    private val playbackController: PlaybackController,
    private val displayPreferences: LibraryDisplayPreferences,
) : ViewModel() {
    class Factory(
        private val syncStore: AndroidLibrarySyncStore,
        private val playbackController: PlaybackController,
        private val displayPreferences: LibraryDisplayPreferences,
    ) : androidx.lifecycle.ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T {
            return LibraryTracksViewModel(syncStore, playbackController, displayPreferences) as T
        }
    }

    private val filterQueryFlow = MutableStateFlow("")

    val homeUiState: StateFlow<HomeUiState> = combine(syncStore.tracks, syncStore.lastListenedAt) { rawTracks, lastListenedAt ->
            HomeUiState(
                isLoaded = true,
                keepListeningTracks = keepListeningTracks(rawTracks, lastListenedAt),
                mostPlayedTracks = mostPlayedTracks(rawTracks),
                forgottenTracks = forgottenTracks(rawTracks),
            )
        }
        .flowOn(Dispatchers.Default)
        .stateIn(
            scope = viewModelScope,
            started = SharingStarted.WhileSubscribed(5_000),
            initialValue = HomeUiState(),
        )

    val uiState: StateFlow<LibraryTracksUiState> = combine(
        syncStore.tracks,
        displayPreferences.trackSort.selection,
        filterQueryFlow,
    ) { rawTracks, (option, order), query ->
        val filtered = rawTracks.filter { track ->
            matchesVisibleTrackTextFilter(query, track)
        }
        val sorted = sortTracks(filtered, option, order)
        val recent = rawTracks
            .sortedWith(compareByDescending<LibraryTrack> { it.createdAt }.thenBy(libraryAlphabeticalComparator) { it.sortTitle }.thenBy { it.id })
            .take(50)
        LibraryTracksUiState(
            isLoaded = true,
            tracks = sorted,
            recentTracks = recent,
            filterQuery = query,
            sortOption = option,
            sortOrder = order,
        )
    }.flowOn(Dispatchers.Default).stateIn(
        scope = viewModelScope,
        started = SharingStarted.WhileSubscribed(5000),
        initialValue = LibraryTracksUiState(isLoaded = false),
    )

    fun setSortOption(option: TrackSortOption) {
        viewModelScope.launch { displayPreferences.trackSort.setOption(option) }
    }

    fun setFilterQuery(query: String) {
        filterQueryFlow.value = query
    }

    fun toggleSortOrder() {
        viewModelScope.launch { displayPreferences.trackSort.toggleOrder() }
    }

    fun playTrack(trackId: String) {
        playFromQueue(trackId, uiState.value.tracks, "Track row")
    }

    fun playRecentTrack(trackId: String) {
        playFromQueue(trackId, uiState.value.recentTracks, "Recently added track")
    }

    fun playHomeTrack(tracks: List<LibraryTrack>, trackId: String) {
        playFromQueue(trackId, tracks, "Home track")
    }

    fun playAll(shuffle: Boolean) {
        collectionPlaybackRequestFor(uiState.value.tracks.map { it.id }, shuffle)?.let { request ->
            if (shuffle) playbackController.shuffle(request) else playbackController.play(request)
        }
    }

    private fun playFromQueue(trackId: String, queueTracks: List<LibraryTrack>, source: String) {
        playbackRequestFor(queueTracks, trackId)?.let { request ->
            Log.d(PlaybackLogTag, "$source clicked id=$trackId queueSize=${request.trackIds.size} startIndex=${request.startIndex}")
            playbackController.play(request)
        } ?: Log.w(PlaybackLogTag, "$source click ignored: id=$trackId is not in its visible queue")
    }
}

internal const val HomeTrackLimit = 28

internal fun keepListeningTracks(tracks: List<LibraryTrack>, lastListenedAt: Map<String, Long>): List<LibraryTrack> = tracks
    .filter { it.id in lastListenedAt }
    .sortedWith(compareByDescending<LibraryTrack> { lastListenedAt.getValue(it.id) }.thenBy(libraryAlphabeticalComparator) { it.sortTitle }.thenBy { it.id })
    .take(HomeTrackLimit)

internal fun mostPlayedTracks(tracks: List<LibraryTrack>): List<LibraryTrack> = tracks
    .filter { it.playCount > 0 }
    .sortedWith(compareByDescending<LibraryTrack> { it.playCount }.thenBy(libraryAlphabeticalComparator) { it.sortTitle }.thenBy { it.id })
    .take(HomeTrackLimit)

internal fun forgottenTracks(tracks: List<LibraryTrack>): List<LibraryTrack> = tracks
    .sortedWith(compareBy<LibraryTrack> { it.playCount }.thenBy { it.updatedAt }.thenBy(libraryAlphabeticalComparator) { it.sortTitle }.thenBy { it.id })
    .take(HomeTrackLimit)

/** Keeps track search aligned with the title and artist labels rendered in each row. */
internal fun matchesVisibleTrackTextFilter(query: String, track: LibraryTrack): Boolean =
    matchesLibraryTextFilter(query, track.title, track.artists)

internal fun playbackRequestFor(tracks: List<LibraryTrack>, trackId: String): PlaybackRequest? {
    val startIndex = tracks.indexOfFirst { it.id == trackId }
    return startIndex.takeIf { it >= 0 }?.let { PlaybackRequest(tracks.map { track -> track.id }, it) }
}

/** Bounds a collection action before it crosses the Android service Intent boundary. */
internal fun collectionPlaybackRequestFor(
    trackIds: List<String>,
    shuffle: Boolean,
    random: Random = Random.Default,
): PlaybackRequest? {
    val distinctIds = trackIds.distinct()
    val selected = if (shuffle) {
        distinctIds.shuffled(random).take(MaxPlaybackQueueSize)
    } else {
        distinctIds.take(MaxPlaybackQueueSize)
    }
    return selected.takeIf(List<String>::isNotEmpty)?.let(::PlaybackRequest)
}

internal fun sortTracks(
    tracks: List<LibraryTrack>,
    option: TrackSortOption,
    order: SortOrder,
): List<LibraryTrack> {
    val comparator = when (option) {
        TrackSortOption.Name -> compareBy<LibraryTrack, String>(libraryAlphabeticalComparator) { it.sortTitle }
            .thenBy(libraryAlphabeticalComparator) { it.sortArtists }
        TrackSortOption.Artist -> compareBy<LibraryTrack, String>(libraryAlphabeticalComparator) { it.sortArtists }
        TrackSortOption.Duration -> compareBy<LibraryTrack> { it.duration }
        TrackSortOption.Album -> compareBy<LibraryTrack, String>(libraryAlphabeticalComparator) {
            it.albumSortTitle.ifBlank { it.album }
        }
        TrackSortOption.Year -> return sortTracksByDate(tracks, order) { it.yearForSorting.takeIf { year -> year > 0 } }
        TrackSortOption.ReleaseDate -> return sortTracksByDate(tracks, order, LibraryTrack::releaseDateForSorting)
        TrackSortOption.OriginalDate -> return sortTracksByDate(tracks, order, LibraryTrack::originalDateForSorting)
        TrackSortOption.PlayCount -> compareBy<LibraryTrack> { it.playCount }
        TrackSortOption.DiscNumber -> compareBy<LibraryTrack> { it.discNumber }
        TrackSortOption.TrackNumber -> compareBy<LibraryTrack> { it.trackNumber }
        TrackSortOption.AlbumArtist -> compareBy<LibraryTrack, String>(libraryAlphabeticalComparator) { it.rawAlbumArtistNames }
        TrackSortOption.Composer -> compareBy<LibraryTrack, String>(libraryAlphabeticalComparator) { it.rawComposerNames }
        TrackSortOption.DateAdded -> compareBy<LibraryTrack> { it.createdAt }
    }
    val withTieBreaks = if (option == TrackSortOption.Name) {
        comparator
    } else {
        comparator.thenBy(libraryAlphabeticalComparator) { it.sortTitle }
    }.thenBy { it.id }

    val sorted = tracks.sortedWith(withTieBreaks)
    return if (order == SortOrder.Descending) {
        sorted.reversed()
    } else {
        sorted
    }
}

private fun <T : Comparable<T>> sortTracksByDate(
    tracks: List<LibraryTrack>,
    order: SortOrder,
    date: (LibraryTrack) -> T?,
): List<LibraryTrack> {
    val (known, unknown) = tracks.partition { date(it) != null }
    val knownSorted = known.sortedWith(
        compareBy<LibraryTrack> { date(it) }
            .thenBy(libraryAlphabeticalComparator) { it.sortTitle }
            .thenBy { it.id },
    )
    val addedAt = unknown.associate { track ->
        track.id to runCatching { Instant.parse(track.createdAt) }.getOrNull()
    }
    val unknownSorted = unknown.sortedWith(
        compareByDescending<LibraryTrack> { addedAt[it.id] }
            .thenBy(libraryAlphabeticalComparator) { it.sortTitle.ifBlank { it.title } }
            .thenBy { it.id },
    )
    return if (order == SortOrder.Descending) knownSorted.asReversed() + unknownSorted else unknownSorted + knownSorted
}
