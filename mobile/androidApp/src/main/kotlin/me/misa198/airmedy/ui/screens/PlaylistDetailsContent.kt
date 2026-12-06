package me.misa198.airmedy.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.MutatePriority
import androidx.compose.foundation.gestures.ScrollScope
import androidx.compose.foundation.gestures.ScrollableState
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.HazeState
import me.misa198.airmedy.R
import me.misa198.airmedy.ui.components.ArtworkHeroBackdrop
import me.misa198.airmedy.ui.components.DetailHero
import me.misa198.airmedy.ui.components.HeroCard
import me.misa198.airmedy.ui.components.MaterialSymbols
import me.misa198.airmedy.ui.components.MaterialSymbol
import me.misa198.airmedy.ui.components.PlaylistArtwork
import me.misa198.airmedy.ui.components.TrackRow
import me.misa198.airmedy.ui.components.TrackContextMenu
import me.misa198.airmedy.ui.components.TrackContextMenuActions
import me.misa198.airmedy.ui.components.TrackContextArtist
import me.misa198.airmedy.ui.components.TrackContextBottomSheetRequest
import me.misa198.airmedy.ui.components.PlaylistContextMenu
import me.misa198.airmedy.ui.components.AirmedyDialog
import me.misa198.airmedy.ui.components.AirmedyPillButtonVariant
import me.misa198.airmedy.ui.components.trackInfoArtworkSize
import me.misa198.airmedy.ui.components.liquidGlassBackground
import me.misa198.airmedy.player.PlaybackQueueSnapshot
import me.misa198.airmedy.ui.theme.LocalAirmedyColors
import sh.calvin.reorderable.ReorderableItem
import sh.calvin.reorderable.ReorderableCollectionItemScope
import sh.calvin.reorderable.rememberReorderableLazyListState
import sh.calvin.reorderable.rememberScroller

private const val PlaylistTrackDividerTag = "playlist-detail-track-divider"

@Composable
internal fun PlaylistDetailsContent(
    uiState: PlaylistDetailsUiState,
    modifier: Modifier = Modifier,
    contentPadding: PaddingValues = PaddingValues(),
    hazeState: HazeState? = null,
    onHeroColorChanged: (Color) -> Unit = {},
    onPlay: () -> Unit = {},
    onShuffle: () -> Unit = {},
    onTrackClick: (String) -> Unit = {},
    playbackQueue: PlaybackQueueSnapshot = PlaybackQueueSnapshot(),
    onTrackPlayNext: (String) -> Unit = {},
    onTrackAddToQueue: (String) -> Unit = {},
    onTrackFavoriteToggle: (String, Boolean) -> Unit = { _, _ -> },
    onTrackArtistClick: (TrackContextArtist) -> Unit = {},
    onTrackRemoveFromPlaylist: (String) -> Unit = {},
    onTrackMove: (String, String?, String?) -> Unit = { _, _, _ -> },
    onTrackContextBottomSheet: (TrackContextBottomSheetRequest) -> Unit = {},
    onPlaylistPlayNext: (List<String>) -> Unit = {},
    onPlaylistAddToQueue: (List<String>) -> Unit = {},
    onPlaylistUpdate: (String, String, android.net.Uri?, Boolean) -> Unit = { _, _, _, _ -> },
    onPlaylistDelete: (String) -> Unit = {},
) {
    val playlist = uiState.playlist
    if (playlist == null) {
        HeroCard(
            symbol = MaterialSymbols.QueueMusic,
            title = stringResource(R.string.playlist_details_empty_title),
            description = stringResource(R.string.playlist_details_empty_description),
            modifier = modifier.fillMaxSize().padding(contentPadding),
        )
        return
    }
    val colors = LocalAirmedyColors.current
    var contextTrack by remember(playlist.id) { mutableStateOf<String?>(null) }
    var playlistMenuExpanded by remember(playlist.id) { mutableStateOf(false) }
    var showPlaylistEditor by remember(playlist.id) { mutableStateOf(false) }
    var showDeleteConfirmation by remember(playlist.id) { mutableStateOf(false) }
    var isReordering by remember(playlist.id) { mutableStateOf(false) }
    var orderedTrackIds by remember(playlist.id) { mutableStateOf(uiState.tracks.map { it.id }) }
    var draggedTrackId by remember { mutableStateOf<String?>(null) }
    var draggedTrackInitialIndex by remember { mutableStateOf(-1) }
    val latestOrderedTrackIds = rememberUpdatedState(orderedTrackIds)
    val latestOnTrackMove = rememberUpdatedState(onTrackMove)
    val haptics = LocalHapticFeedback.current
    val listState = rememberLazyListState()
    // The list draws under the page header and the navigation chrome; auto-scroll starts at the
    // edges of the area the finger can actually reach. The padding is held for the length of a drag:
    // a new value would replace the reorder state and drop the row being dragged.
    val isDraggingTrack = draggedTrackId != null
    val reachablePadding = PaddingValues(
        top = contentPadding.calculateTopPadding(),
        bottom = contentPadding.calculateBottomPadding(),
    )
    val paddingAtDragStart = remember(isDraggingTrack) { reachablePadding }
    var listTopInWindow by remember { mutableFloatStateOf(0f) }
    // Window top of the held row as the reorder library places it, before the clamp below.
    var draggedRowTop by remember { mutableFloatStateOf(Float.NaN) }
    val latestIsDraggingTrack = rememberUpdatedState(isDraggingTrack)
    // After a drop the library animates the row from the finger back to its slot; the clamp stays on
    // that row until the animation has settled, so it does not jump up to the finger first.
    var settlingTrackId by remember { mutableStateOf<String?>(null) }
    androidx.compose.runtime.LaunchedEffect(settlingTrackId, isDraggingTrack) {
        if (settlingTrackId != null && !isDraggingTrack) {
            kotlinx.coroutines.delay(PlaylistDropSettleMillis)
            settlingTrackId = null
        }
    }
    // Auto-scroll toward the hero stops once the hero reaches the held row: the row is then first.
    val reorderScrollState = remember(listState) {
        PlaylistReorderScrollState(listState) {
            if (!latestIsDraggingTrack.value || draggedRowTop.isNaN()) Float.POSITIVE_INFINITY
            else playlistHeroBottom(listState, listTopInWindow)?.let { draggedRowTop - it } ?: Float.POSITIVE_INFINITY
        }
    }
    val reorderableState = rememberReorderableLazyListState(
        listState,
        scrollThresholdPadding = if (isDraggingTrack) paddingAtDragStart else reachablePadding,
        scroller = rememberScroller(
            scrollableState = reorderScrollState,
            pixelAmountProvider = { listState.layoutInfo.viewportSize.height * 0.05f },
        ),
    ) { from, to ->
        if (from.index != to.index) {
            orderedTrackIds = movePlaylistTrack(orderedTrackIds, playlistTrackIndex(from.index), playlistTrackIndex(to.index))
            haptics.performHapticFeedback(HapticFeedbackType.Confirm)
        }
    }
    val context = LocalContext.current
    val count = pluralStringResource(R.plurals.playlist_details_track_count, uiState.tracks.size, uiState.tracks.size)
    val totalDurationSeconds = remember(uiState.tracks) { playlistTotalDurationSeconds(uiState.tracks) }
    val duration = formatPlaylistTotalDuration(
        totalDurationSeconds,
        day = { context.getString(R.string.playlist_duration_day, it) },
        hour = { context.getString(R.string.playlist_duration_hour, it) },
        minute = { context.getString(R.string.playlist_duration_minute, it) },
        second = { context.getString(R.string.playlist_duration_second, it) },
    )
    val name = if (playlist.id == FavoritesPlaylistId) stringResource(R.string.library_favorites) else playlist.name
    val trackIds = remember(uiState.tracks) { uiState.tracks.map { it.id } }
    val tracksById = remember(uiState.tracks) { uiState.tracks.associateBy { it.id } }
    androidx.compose.runtime.LaunchedEffect(uiState.tracks, isReordering) {
        if (!isReordering) orderedTrackIds = uiState.tracks.map { it.id }
    }
    LazyColumn(
        modifier.fillMaxSize().onGloballyPositioned { listTopInWindow = it.positionInWindow().y },
        state = listState,
        contentPadding = PaddingValues(bottom = contentPadding.calculateBottomPadding()),
        // While a row is held only reorder auto-scroll moves the list.
        userScrollEnabled = !isDraggingTrack,
    ) {
        item("hero") {
            ArtworkHeroBackdrop(uiState.artworkPaths.firstOrNull(), Modifier.fillMaxWidth(), onHeroColorChanged) {
                DetailHero(
                    title = name,
                    metadata = stringResource(R.string.playlist_details_metadata, count, duration),
                    playLabel = stringResource(R.string.player_play),
                    shuffleLabel = stringResource(R.string.player_shuffle),
                    moreLabel = stringResource(if (isReordering) R.string.playlist_reorder_done else R.string.album_row_more_options),
                    moreSymbol = if (isReordering) MaterialSymbols.Check else MaterialSymbols.MoreVert,
                    modifier = Modifier.fillMaxWidth().padding(
                        start = 24.dp,
                        top = contentPadding.calculateTopPadding(),
                        end = 24.dp,
                        bottom = 20.dp,
                    ),
                    artworkSize = trackInfoArtworkSize,
                    fallbackSymbol = if (playlist.id == FavoritesPlaylistId) MaterialSymbols.Star else MaterialSymbols.QueueMusic,
                    artworkContent = {
                        PlaylistArtwork(playlist.id, uiState.artworkPaths, size = trackInfoArtworkSize)
                    },
                    onPlayClick = onPlay,
                    onShuffleClick = onShuffle,
                    onMoreClick = { if (isReordering) isReordering = false else playlistMenuExpanded = true },
                    moreAction = { action ->
                        if (isReordering) action()
                        else PlaylistContextMenu(
                            playlistId = playlist.id,
                            trackIds = trackIds,
                            expanded = playlistMenuExpanded,
                            onDismiss = { playlistMenuExpanded = false },
                            hazeState = hazeState,
                            onPlayNext = onPlaylistPlayNext,
                            onAddToQueue = onPlaylistAddToQueue,
                            onReorder = { isReordering = true },
                            onEdit = { showPlaylistEditor = true },
                            onDelete = { showDeleteConfirmation = true },
                            anchor = action,
                        )
                    },
                )
            }
        }
        items(orderedTrackIds, key = { it }) { trackId ->
            val track = tracksById[trackId] ?: return@items
            val isLast = trackId == orderedTrackIds.lastOrNull()
            if (isReordering) {
                // ReorderableItem must be the item's only root so drag offsets match the measured item.
                ReorderableItem(reorderableState, key = trackId) { isDragging ->
                    // The reorder library lets the held row follow the finger anywhere; keep it between the
                    // hero and the end of the list, measured outside this correction so it cannot feed back.
                    val clamped = isDragging || settlingTrackId == trackId
                    var rowTop by remember { mutableFloatStateOf(Float.NaN) }
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .onGloballyPositioned {
                                if (clamped) rowTop = it.positionInWindow().y
                                if (isDragging) draggedRowTop = rowTop
                            }
                            .graphicsLayer {
                                translationY = if (clamped && !rowTop.isNaN()) {
                                    playlistDragCorrection(listState, listTopInWindow, rowTop, size.height, orderedTrackIds.lastOrNull())
                                } else 0f
                            },
                    ) {
                        // The held row draws its own full-width border, so its inset dividers stay hidden
                        // (keeping their height so the row does not shift).
                        PlaylistTrackDivider(visible = !isDragging)
                        TrackRow(
                            title = track.title,
                            artist = track.artists,
                            artworkPath = track.artworkPath,
                            modifier = Modifier.fillMaxWidth().then(
                                if (isDragging) Modifier.liquidGlassBackground(
                                    hazeState, colors, hazeBlurRadius = 30.dp, glassTint = colors.glassElevated,
                                ).border(1.dp, colors.borderGlass) else Modifier,
                            ),
                            trailingContent = {
                                PlaylistDragHandle(
                                    isDragged = isDragging,
                                    modifier = playlistDragHandleModifier(
                                        onStart = {
                                            settlingTrackId = trackId
                                            draggedTrackId = trackId
                                            draggedTrackInitialIndex = orderedTrackIds.indexOf(trackId)
                                        },
                                        onStop = {
                                            draggedTrackId?.let { movedTrackId ->
                                                if (latestOrderedTrackIds.value.indexOf(movedTrackId) != draggedTrackInitialIndex) {
                                                    val (previous, next) = playlistMoveAnchors(latestOrderedTrackIds.value, movedTrackId)
                                                    latestOnTrackMove.value(movedTrackId, previous, next)
                                                }
                                            }
                                            draggedTrackId = null
                                            draggedTrackInitialIndex = -1
                                            draggedRowTop = Float.NaN
                                        },
                                    ),
                                )
                            },
                        )
                        if (isLast) PlaylistTrackDivider(visible = !isDragging)
                    }
                }
            } else {
                Column(Modifier.fillMaxWidth()) {
                    PlaylistTrackDivider()
                    TrackContextMenu(
                        track = track,
                        expanded = contextTrack == track.id,
                        onDismiss = { if (contextTrack == track.id) contextTrack = null },
                        actions = TrackContextMenuActions(
                            addToPlaylist = false,
                            removeFromPlaylist = playlist.id != FavoritesPlaylistId,
                        ),
                        hazeState = hazeState,
                        playbackQueue = playbackQueue,
                        onPlayNext = { onTrackPlayNext(it.id) },
                        onAddToQueue = { onTrackAddToQueue(it.id) },
                        onFavoriteChange = { item, favorite -> onTrackFavoriteToggle(item.id, favorite) },
                        onGoToArtist = onTrackArtistClick,
                        onRemoveFromPlaylist = { onTrackRemoveFromPlaylist(it.id) },
                        onBottomSheetRequested = onTrackContextBottomSheet,
                    ) {
                        TrackRow(
                            title = track.title, artist = track.artists, artworkPath = track.artworkPath,
                            modifier = Modifier.fillMaxWidth(), onClick = { onTrackClick(track.id) },
                            onMoreClick = { contextTrack = track.id }, onLongClick = { contextTrack = track.id },
                        )
                    }
                    if (isLast) PlaylistTrackDivider()
                }
            }
        }
    }
    if (showPlaylistEditor) {
        EditPlaylistBottomSheet(
            initialName = playlist.name,
            artworkPath = uiState.customArtworkPath,
            showNameInput = playlist.id != FavoritesPlaylistId,
            onDismiss = { showPlaylistEditor = false },
            onSave = { name, artwork, clearArtwork -> onPlaylistUpdate(playlist.id, name, artwork, clearArtwork); showPlaylistEditor = false },
        )
    }
    if (showDeleteConfirmation) {
        AirmedyDialog(
            title = stringResource(R.string.playlist_delete_confirm_title),
            description = stringResource(R.string.playlist_delete_confirm_description),
            dismissLabel = stringResource(R.string.cancel),
            onDismiss = { showDeleteConfirmation = false },
            confirmLabel = stringResource(R.string.playlist_delete),
            onConfirm = { onPlaylistDelete(playlist.id); showDeleteConfirmation = false },
            confirmVariant = AirmedyPillButtonVariant.Destructive,
        )
    }
}

@Composable
private fun PlaylistTrackDivider(visible: Boolean = true) {
    Box(
        Modifier.fillMaxWidth().padding(horizontal = 22.dp).height(1.dp)
            .background(if (visible) LocalAirmedyColors.current.borderGlass else Color.Transparent)
            .testTag(PlaylistTrackDividerTag),
    )
}

@Composable
private fun PlaylistDragHandle(isDragged: Boolean, modifier: Modifier) {
    val colors = LocalAirmedyColors.current
    androidx.compose.foundation.layout.Box(
        Modifier.size(48.dp).then(modifier),
        contentAlignment = androidx.compose.ui.Alignment.Center,
    ) {
        MaterialSymbol(MaterialSymbols.Menu, stringResource(R.string.playlist_reorder_drag_handle), size = 24.dp, tint = if (isDragged) colors.textMain else colors.textMuted)
    }
}

private fun ReorderableCollectionItemScope.playlistDragHandleModifier(onStart: () -> Unit, onStop: () -> Unit) =
    Modifier.longPressDraggableHandle(onDragStarted = { onStart() }, onDragStopped = onStop)

/**
 * How far to shift a held row, whose top is at [rowTop] in the window, so it stays below the hero
 * and above the bottom of the last track whenever those edges are on screen.
 */
private fun playlistDragCorrection(
    listState: LazyListState,
    listTop: Float,
    rowTop: Float,
    rowHeight: Float,
    lastTrackId: String?,
): Float {
    val items = listState.layoutInfo.visibleItemsInfo
    val upper = playlistHeroBottom(listState, listTop)
    val lower = items.lastOrNull()?.takeIf { it.key == lastTrackId }?.let { listTop + it.offset + it.size }
    return playlistDragClamp(rowTop, rowHeight, upper, lower)
}

private fun playlistHeroBottom(listState: LazyListState, listTop: Float): Float? =
    listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == "hero" }?.let { listTop + it.offset + it.size }

/**
 * The list as reorder auto-scroll sees it: scrolling back stops after [backwardRoom] pixels, and
 * the list reports it cannot scroll back once there is no room left.
 */
private class PlaylistReorderScrollState(
    private val list: LazyListState,
    private val backwardRoom: () -> Float,
) : ScrollableState by list {
    override val canScrollBackward: Boolean
        get() = list.canScrollBackward && backwardRoom() > 0.5f

    override suspend fun scroll(scrollPriority: MutatePriority, block: suspend ScrollScope.() -> Unit) {
        list.scroll(scrollPriority) {
            val listScope = this
            object : ScrollScope {
                override fun scrollBy(pixels: Float): Float =
                    listScope.scrollBy(if (pixels < 0f) playlistBackwardScroll(pixels, backwardRoom()) else pixels)
            }.block()
        }
    }
}

/** Limits a backward (negative) scroll of [pixels] to the [room] left before the row reaches the hero. */
internal fun playlistBackwardScroll(pixels: Float, room: Float): Float = maxOf(pixels, -room.coerceAtLeast(0f))

internal fun playlistDragClamp(rowTop: Float, rowHeight: Float, upper: Float?, lower: Float?): Float = when {
    upper != null && rowTop < upper -> upper - rowTop
    lower != null && rowTop + rowHeight > lower -> lower - (rowTop + rowHeight)
    else -> 0f
}

/** Long enough for the reorder library's drop animation to bring the row back to its slot. */
private const val PlaylistDropSettleMillis = 600L

internal fun movePlaylistTrack(trackIds: List<String>, fromIndex: Int, toIndex: Int): List<String> =
    trackIds.toMutableList().apply { if (fromIndex in indices && toIndex in indices && fromIndex != toIndex) add(toIndex, removeAt(fromIndex)) }

// The playlist hero occupies LazyColumn index 0; track rows begin immediately after it.
internal fun playlistTrackIndex(lazyListIndex: Int): Int = lazyListIndex - 1
