package me.misa198.airmedy.ui.navigation

import android.provider.Settings
import android.util.Log
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.BlurredEdgeTreatment
import androidx.compose.ui.draw.blur
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import me.misa198.airmedy.R
import me.misa198.airmedy.lyrics.Lyric
import me.misa198.airmedy.lyrics.LyricsAuxiliaryChoices
import me.misa198.airmedy.lyrics.LyricsAuxiliaryTrackId
import me.misa198.airmedy.lyrics.LyricsAuxiliaryTracks
import me.misa198.airmedy.lyrics.LyricsPlaybackContent
import me.misa198.airmedy.lyrics.LyricsTimeline
import me.misa198.airmedy.lyrics.PrepareLyrics
import me.misa198.airmedy.ui.components.LyricsCreditText
import me.misa198.airmedy.ui.components.AirmedyIconButton
import me.misa198.airmedy.ui.components.AirmedyIconButtonVariant
import me.misa198.airmedy.ui.components.AnchoredPopupMenu
import me.misa198.airmedy.ui.components.ContextActionMenu
import me.misa198.airmedy.ui.components.ContextActionMenuEntry
import me.misa198.airmedy.ui.components.MaterialSymbol
import me.misa198.airmedy.ui.components.MaterialSymbols
import me.misa198.airmedy.ui.components.sliderFilledTrackColor
import me.misa198.airmedy.ui.theme.LocalAirmedyColors
import dev.chrisbanes.haze.HazeState
import java.util.Locale
import kotlin.math.max
import kotlin.math.min

/** Larger backward moves are real seeks and apply immediately. */
private const val LyricsClockBackwardToleranceMs = 250.0
private const val LyricsResumeFollowingMs = 3_000L
private const val LyricsLineSeekHoldNanos = 1_000_000_000L

/** Distance from the panel top to the active row, just below the top edge fade. */
private val LyricsFollowOffset = 40.dp
private val SquareLyricsFollowOffset = 24.dp

/** Edge fades like the macOS fullscreen lyrics mask, so rows dissolve instead of being sliced. */
private val LyricsBottomFade = 96.dp

private fun Modifier.lyricsEdgeFade(topFade: Dp): Modifier = this
    .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
    .drawWithContent {
        drawContent()
        val top = (topFade.toPx() / size.height).coerceIn(0f, 0.5f)
        val bottom = (1f - LyricsBottomFade.toPx() / size.height).coerceIn(0.5f, 1f)
        drawRect(
            Brush.verticalGradient(0f to Color.Transparent, top to Color.Black, bottom to Color.Black, 1f to Color.Transparent),
            blendMode = BlendMode.DstIn,
        )
    }

internal enum class LyricsFollowState { Following, Browsing, Resuming }

/** macOS `LyricsFollowState.animatesScroll`. */
internal fun lyricsAnimatesScroll(
    state: LyricsFollowState,
    previous: LyricsTimeline.Row?,
    current: LyricsTimeline.Row,
    visibleRows: Set<LyricsTimeline.Row>,
): Boolean = state == LyricsFollowState.Resuming || (previous != current && (previous ?: current) in visibleRows)

/** Keeps the lyrics clock from stepping back when a sample lands slightly behind the extrapolated time. */
internal class LyricsPresentationClock {
    private var latest: Double? = null

    fun milliseconds(sampled: Double): Double {
        val previous = latest
        if (previous != null && sampled < previous && previous - sampled <= LyricsClockBackwardToleranceMs) return previous
        latest = sampled
        return sampled
    }
}

private sealed interface PreparedLyrics {
    data object Loading : PreparedLyrics
    data object Invalid : PreparedLyrics
    data class Ready(val content: LyricsPlaybackContent) : PreparedLyrics
}

private fun LyricsTimeline.Row.key(): String = when (this) {
    is LyricsTimeline.Row.Group -> "group-$index"
    is LyricsTimeline.Row.Interlude -> "interlude-${gap.nextGroupIndex}"
}

private const val CreditRowKey = "credit"

@Composable
internal fun FullScreenPlayerLyricsPanel(
    trackId: String,
    lyric: Lyric?,
    loading: Boolean = false,
    visible: Boolean = true,
    glowEnabled: Boolean = false,
    auxiliaryChoices: LyricsAuxiliaryChoices = LyricsAuxiliaryChoices(),
    onAuxiliaryChoicesChange: (LyricsAuxiliaryChoices) -> Unit = {},
    currentPositionMs: Long,
    isPlaying: Boolean = false,
    pendingSeekPositionMs: Long? = null,
    seekRequestId: Long = 0L,
    onSeek: (Long) -> Unit,
    modifier: Modifier = Modifier,
    useLargeText: Boolean = false,
    compactFollow: Boolean = false,
    textScale: Float = 1f,
    showControlsButton: Boolean = false,
    onShowControls: () -> Unit = {},
    hazeState: HazeState? = null,
) {
    val prepared by produceState<PreparedLyrics>(PreparedLyrics.Loading, lyric) {
        value = if (lyric == null || lyric.content.isBlank()) {
            PreparedLyrics.Invalid
        } else {
            withContext(Dispatchers.Default) {
                try {
                    PreparedLyrics.Ready(PrepareLyrics(lyric))
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    // Never log lyric text; the source and format identify the failing document.
                    Log.w("AirmedyLyrics", "Lyrics parse failed source=${lyric.source} format=${lyric.format}: ${error.message}")
                    PreparedLyrics.Invalid
                }
            }
        }
    }
    val content = (prepared as? PreparedLyrics.Ready)?.content
    var animateLayoutChanges by remember(trackId, visible, loading) { mutableStateOf(false) }
    val auxiliary = (content as? LyricsPlaybackContent.Timed)?.auxiliary?.takeUnless(LyricsAuxiliaryTracks::isEmpty)
    val cornerButtons = (if (auxiliary != null) 1 else 0) + (if (showControlsButton) 1 else 0)
    val typography = MaterialTheme.typography
    val mainStyle = if (useLargeText) {
        typography.headlineSmall.copy(fontSize = 28.sp * textScale, lineHeight = 38.sp * textScale, fontWeight = FontWeight.SemiBold)
    } else {
        typography.headlineSmall.copy(fontWeight = FontWeight.SemiBold)
    }
    val styles = LyricTextStyles(mainStyle)
    Box(modifier = modifier.padding(top = 8.dp)) {
        when {
            loading -> LyricsLoadingState(Modifier.fillMaxSize())
            lyric == null || lyric.content.isBlank() -> LyricsMessage(stringResource(R.string.player_lyrics_not_available), Modifier.fillMaxSize())
            prepared == PreparedLyrics.Loading -> LyricsLoadingState(Modifier.fillMaxSize())
            prepared == PreparedLyrics.Invalid -> LyricsMessage(stringResource(R.string.player_lyrics_invalid), Modifier.fillMaxSize().testTag("lyrics_invalid"))
            content is LyricsPlaybackContent.Plain -> PlainLyricsList(
                content.text, lyric.credit, styles, Modifier.fillMaxSize(),
            )
            content is LyricsPlaybackContent.Timed -> TimedLyricsList(
                trackId = trackId,
                timeline = content.timeline,
                auxiliary = content.auxiliary,
                credit = lyric.credit,
                choices = auxiliaryChoices,
                styles = styles,
                currentPositionMs = currentPositionMs,
                isPlaying = isPlaying,
                pendingSeekPositionMs = pendingSeekPositionMs,
                seekRequestId = seekRequestId,
                visible = visible,
                glowEnabled = glowEnabled,
                animateLayoutChanges = animateLayoutChanges,
                preferredFollowOffset = if (compactFollow) SquareLyricsFollowOffset else LyricsFollowOffset,
                bottomInset = if (cornerButtons > 0) LyricsCornerButtonSize * cornerButtons + LyricsCornerButtonGap * (cornerButtons - 1) + 24.dp else 0.dp,
                onSeek = onSeek,
                modifier = Modifier.fillMaxSize(),
            )
        }
        // The language picker sits above the show-controls button with a small gap.
        Column(Modifier.align(Alignment.BottomEnd), horizontalAlignment = Alignment.End) {
            if (auxiliary != null) {
                LyricsAuxiliaryMenuButton(auxiliary, auxiliaryChoices, hazeState) {
                    animateLayoutChanges = visible
                    onAuxiliaryChoicesChange(it)
                }
            }
            AnimatedVisibility(
                visible = showControlsButton,
                enter = expandVertically(tween(QueueReorderTransitionDurationMs, easing = FastOutSlowInEasing), expandFrom = Alignment.Top) +
                    fadeIn(tween(QueueReorderControlsFadeDurationMs)),
                exit = shrinkVertically(tween(QueueReorderTransitionDurationMs, easing = FastOutSlowInEasing), shrinkTowards = Alignment.Top) +
                    fadeOut(tween(QueueReorderControlsFadeDurationMs)),
            ) {
                LyricsShowControlsButton(
                    onClick = onShowControls,
                    modifier = Modifier.padding(top = if (auxiliary != null) LyricsCornerButtonGap else 0.dp),
                )
            }
        }
    }
}

private val LyricsCornerButtonSize = 48.dp
private val LyricsCornerButtonGap = 8.dp

/** Brings back the Phone controls collapsed by [LyricsControlsAutoHideState]. */
@Composable
private fun LyricsShowControlsButton(onClick: () -> Unit, modifier: Modifier = Modifier) {
    val colors = LocalAirmedyColors.current
    AirmedyIconButton(
        symbol = MaterialSymbols.KeyboardArrowUp,
        label = stringResource(R.string.player_show_controls),
        onClick = onClick,
        variant = AirmedyIconButtonVariant.Glass,
        tint = colors.onPrimary,
        glassColor = fullScreenSecondaryControlBackground(colors),
        showGlassBorder = false,
        circleSize = LyricsCornerButtonSize,
        iconSize = 20.dp,
        modifier = modifier.testTag("lyrics_show_controls"),
    )
}

@Composable
private fun LyricsLoadingState(modifier: Modifier) {
    val colors = LocalAirmedyColors.current
    val transition = rememberInfiniteTransition(label = "lyrics-loading")
    val shimmerOffset by transition.animateFloat(
        initialValue = -220f,
        targetValue = 500f,
        animationSpec = infiniteRepeatable(tween(1_700, easing = LinearEasing), RepeatMode.Restart),
        label = "lyrics-loading-shimmer",
    )
    val shimmer = Brush.linearGradient(
        colors = listOf(
            colors.foregroundSubtle.copy(alpha = .08f),
            colors.foregroundSubtle.copy(alpha = .16f),
            colors.foregroundSubtle.copy(alpha = .08f),
        ),
        start = Offset(shimmerOffset - 220f, 0f),
        end = Offset(shimmerOffset, 0f),
    )
    Column(modifier = modifier.padding(top = 24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        listOf(280.dp, 108.dp, 238.dp, 84.dp, 264.dp).forEach { width ->
            Box(
                Modifier
                    .height(20.dp)
                    .width(width)
                    .background(shimmer, RoundedCornerShape(8.dp))
                    .testTag("lyrics_loading_skeleton"),
            )
        }
    }
}

@Composable
private fun LyricsMessage(text: String, modifier: Modifier) {
    val colors = LocalAirmedyColors.current
    Text(text = text, color = colors.foregroundSubtle, style = MaterialTheme.typography.bodyLarge, modifier = modifier.padding(top = 24.dp))
}

/** Untimed text as macOS shows it fullscreen: medium weight at 70% opacity, then the credit. */
@Composable
private fun PlainLyricsList(text: String, credit: String, styles: LyricTextStyles, modifier: Modifier) {
    val colors = LocalAirmedyColors.current
    LazyColumn(modifier = modifier.testTag("plain_lyrics_list")) {
        item(key = "text") {
            Text(text = text, color = colors.onPrimary.copy(alpha = 0.7f), style = styles.plain, modifier = Modifier.fillMaxWidth())
        }
        item(key = CreditRowKey) {
            Box(Modifier.padding(top = 24.dp)) { LyricsCreditText(credit, styles.credit, colors.onPrimary.copy(alpha = 0.7f)) }
        }
    }
}

private class LyricsLineSeek(val fromFocus: LyricsTimeline.Row?, val startedNanos: Long) {
    /** Follow again once playback leaves the line it was on when the listener tapped another line. */
    fun canFollow(focus: LyricsTimeline.Row?, nowNanos: Long): Boolean =
        focus != fromFocus || nowNanos - startedNanos >= LyricsLineSeekHoldNanos
}

@Composable
private fun TimedLyricsList(
    trackId: String,
    timeline: LyricsTimeline,
    auxiliary: LyricsAuxiliaryTracks,
    credit: String,
    choices: LyricsAuxiliaryChoices,
    styles: LyricTextStyles,
    currentPositionMs: Long,
    isPlaying: Boolean,
    pendingSeekPositionMs: Long?,
    seekRequestId: Long,
    visible: Boolean,
    glowEnabled: Boolean,
    animateLayoutChanges: Boolean,
    preferredFollowOffset: Dp,
    bottomInset: Dp,
    onSeek: (Long) -> Unit,
    modifier: Modifier,
) {
    val colors = LocalAirmedyColors.current
    val context = LocalContext.current
    val density = LocalDensity.current
    val motionEnabled = remember(context) {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) > 0f
    }
    val listState = rememberLazyListState()
    val springs = remember(timeline) { LyricsLineSpring(with(density) { 3.dp.toPx() }) }
    var springEnd by remember(timeline) { mutableStateOf<Double?>(null) }
    var frameNanos by remember { mutableLongStateOf(System.nanoTime()) }
    var followState by remember(timeline) { mutableStateOf(LyricsFollowState.Following) }
    var lineSeek by remember(timeline) { mutableStateOf<LyricsLineSeek?>(null) }
    var previousTarget by remember(timeline) { mutableStateOf<LyricsTimeline.Row?>(null) }
    val clock = remember(trackId) { LyricsPresentationClock() }
    val sampleNanos = remember(currentPositionMs, isPlaying) { System.nanoTime() }
    val lastMilliseconds = remember(timeline) { doubleArrayOf(0.0) }
    val scope = rememberCoroutineScope()

    // Frame clock: karaoke, dots and follow springs sample the display refresh while anything moves.
    LaunchedEffect(visible, isPlaying, springEnd) {
        if (!visible) return@LaunchedEffect
        if (!isPlaying && springEnd == null) {
            frameNanos = System.nanoTime()
            return@LaunchedEffect
        }
        while (true) {
            withFrameNanos { frameNanos = it }
            val end = springEnd
            if (end != null && frameNanos / 1e9 >= end) {
                springs.stop()
                springEnd = null
            }
        }
    }

    val sampled = pendingSeekPositionMs?.toDouble() ?: if (isPlaying) {
        currentPositionMs + max(0L, frameNanos - sampleNanos) / 1e6
    } else {
        currentPositionMs.toDouble()
    }
    val milliseconds = clock.milliseconds(sampled).also { lastMilliseconds[0] = it }
    val frame = timeline.frame(milliseconds)
    val browsing = followState == LyricsFollowState.Browsing
    val canFollow = lineSeek?.canFollow(frame.focus, frameNanos) ?: true
    val target = if (!browsing && canFollow) frame.focus else null

    val rowKeys = remember(timeline, credit) { timeline.rows.map { it.key() } + CreditRowKey }
    val visibleKeys = listState.layoutInfo.visibleItemsInfo.map { it.key }.toSet()
    val visibleRows = timeline.rows.filter { it.key() in visibleKeys }.toSet()

    suspend fun scrollTo(row: LyricsTimeline.Row, animate: Boolean) {
        val index = timeline.rows.indexOf(row)
        if (index < 0) return
        val item = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
        if (animate && motionEnabled && item != null) {
            val moved = listState.scrollBy(item.offset.toFloat())
            springs.move(rowKeys, row.key(), moved.toDouble(), System.nanoTime() / 1e9)
            springEnd = springs.endTime
        } else {
            springs.stop()
            springEnd = null
            if (animate && motionEnabled) listState.animateScrollToItem(index) else listState.scrollToItem(index)
        }
    }

    val isDragged by listState.interactionSource.collectIsDraggedAsState()
    LaunchedEffect(isDragged) {
        if (isDragged) {
            followState = LyricsFollowState.Browsing
            lineSeek = null
            springs.stop()
            springEnd = null
        }
    }
    val resumeFollowing = visible && browsing && !listState.isScrollInProgress
    LaunchedEffect(resumeFollowing) {
        if (!resumeFollowing) return@LaunchedEffect
        delay(LyricsResumeFollowingMs)
        followState = LyricsFollowState.Resuming
    }
    LaunchedEffect(visible) {
        if (!visible) {
            springs.stop()
            springEnd = null
            followState = LyricsFollowState.Following
            lineSeek = null
        }
    }
    LaunchedEffect(target) {
        val current = target ?: return@LaunchedEffect
        lineSeek = null
        // A tapped line is already scrolled into place and may still be springing there; when the
        // seek lands on it, re-aligning without animation would cut that transition short.
        if (current == previousTarget && followState == LyricsFollowState.Following) return@LaunchedEffect
        val animate = visible && lyricsAnimatesScroll(followState, previousTarget, current, visibleRows)
        followState = LyricsFollowState.Following
        previousTarget = current
        scrollTo(current, animate)
    }
    LaunchedEffect(seekRequestId) {
        if (seekRequestId <= 0L) return@LaunchedEffect
        // A slider seek always repositions, even after the listener browsed away.
        followState = LyricsFollowState.Following
        lineSeek = null
        val focus = timeline.frame(lastMilliseconds[0]).focus ?: return@LaunchedEffect
        scrollTo(focus, animate = visible && focus in visibleRows)
        previousTarget = focus
    }
    LaunchedEffect(choices) {
        // Row heights change with the selected auxiliary text; keep the active row in its slot.
        val current = target ?: return@LaunchedEffect
        withFrameNanos { }
        if (animateLayoutChanges) scrollTo(current, animate = true) else scrollTo(current, animate = false)
    }

    val glowActive = glowEnabled && motionEnabled && !browsing
    val dotSize = with(density) { (styles.main.fontSize * 0.33f).toDp() }
    val motionTime = frameNanos / 1e9

    BoxWithConstraints(modifier) {
        val followOffset = minOf(preferredFollowOffset, maxHeight / 2)
        LazyColumn(
            state = listState,
            contentPadding = PaddingValues(top = followOffset, bottom = maxOf(maxHeight - followOffset, bottomInset)),
            verticalArrangement = Arrangement.spacedBy(14.dp),
            modifier = Modifier
                .fillMaxSize()
                .lyricsEdgeFade(preferredFollowOffset - 8.dp)
                .testTag("synced_lyrics_list"),
        ) {
            itemsIndexed(timeline.rows, key = { _, row -> row.key() }) { _, row ->
                val rowKey = row.key()
                val offset = springs.offset(rowKey, motionTime)
                val itemModifier = Modifier
                    .animateItem(fadeInSpec = null, fadeOutSpec = null, placementSpec = if (animateLayoutChanges) tween(LyricsMotionDurationMs, easing = LyricsMotionEasing) else null)
                    .graphicsLayer { translationY = offset }
                when (row) {
                    is LyricsTimeline.Row.Group -> {
                        val group = timeline.groups[row.index]
                        val highlighted = row.index in frame.highlighted
                        LyricGroupRow(
                            index = row.index,
                            group = group,
                            auxiliary = auxiliary.lines[row.index],
                            choices = choices,
                            appearance = LyricRowAppearance.of(LyricRowAppearance.distance(row, frame.focus), highlighted, browsing, timeline.hasWordTiming),
                            highlighted = highlighted,
                            hasWordTiming = timeline.hasWordTiming,
                            browsing = browsing,
                            time = group.renderTime(milliseconds, if (glowActive && timeline.hasWordTiming) 500.0 else 0.0),
                            styles = styles,
                            glowEnabled = glowActive,
                            motionEnabled = motionEnabled,
                            onClick = {
                                lineSeek = LyricsLineSeek(frame.focus, System.nanoTime())
                                followState = LyricsFollowState.Following
                                previousTarget = row
                                onSeek(group.seekTime.toLong())
                                scope.launch { scrollTo(row, animate = true) }
                            },
                            modifier = itemModifier,
                        )
                    }
                    is LyricsTimeline.Row.Interlude -> {
                        val duet = timeline.groups[row.gap.nextGroupIndex].lines[0].isDuet
                        val appearance = LyricRowAppearance.of(LyricRowAppearance.distance(row, frame.focus), frame.focus == row, browsing, true)
                        val opacity by animateFloatAsState(appearance.opacity, lyricsTween(motionEnabled), label = "lyrics-interlude-opacity")
                        val blur by animateDpAsState(appearance.blur, lyricsTween(motionEnabled), label = "lyrics-interlude-blur")
                        Box(
                            itemModifier
                                .fillMaxWidth()
                                .graphicsLayer { alpha = opacity }
                                .blur(blur, BlurredEdgeTreatment.Unbounded)
                                .padding(vertical = dotSize),
                            contentAlignment = if (duet) Alignment.CenterEnd else Alignment.CenterStart,
                        ) {
                            LyricsInterludeDots(
                                gap = row.gap,
                                milliseconds = row.gap.renderTime(milliseconds),
                                browsing = browsing,
                                duet = duet,
                                dotSize = dotSize,
                                color = colors.onPrimary,
                                rowOpacity = opacity,
                                motionEnabled = motionEnabled,
                            )
                        }
                    }
                }
            }
            if (credit.isNotBlank()) {
                item(key = CreditRowKey) {
                    val row = LyricsTimeline.Row.Group(timeline.groups.size)
                    val appearance = LyricRowAppearance.of(LyricRowAppearance.distance(row, frame.focus), false, browsing, timeline.hasWordTiming)
                    val opacity by animateFloatAsState(appearance.opacity, lyricsTween(motionEnabled), label = "lyrics-credit-opacity")
                    val blur by animateDpAsState(appearance.blur, lyricsTween(motionEnabled), label = "lyrics-credit-blur")
                    val offset = springs.offset(CreditRowKey, motionTime)
                    Box(
                        Modifier
                            .graphicsLayer {
                                alpha = opacity
                                translationY = offset
                            }
                            .blur(blur, BlurredEdgeTreatment.Unbounded)
                            .padding(vertical = 8.dp)
                            .lyricScaleInset(trailing = false)
                            .testTag("lyrics_credit"),
                    ) {
                        LyricsCreditText(credit, styles.credit, colors.onPrimary)
                    }
                }
            }
        }
    }
}

private fun <T> lyricsTween(motionEnabled: Boolean) =
    if (motionEnabled) tween<T>(LyricsMotionDurationMs, easing = LyricsMotionEasing) else snap()

@Composable
private fun LyricGroupRow(
    index: Int,
    group: LyricsTimeline.Group,
    auxiliary: List<LyricsAuxiliaryTracks.Line>,
    choices: LyricsAuxiliaryChoices,
    appearance: LyricRowAppearance,
    highlighted: Boolean,
    hasWordTiming: Boolean,
    browsing: Boolean,
    time: Double,
    styles: LyricTextStyles,
    glowEnabled: Boolean,
    motionEnabled: Boolean,
    onClick: () -> Unit,
    modifier: Modifier,
) {
    val colors = LocalAirmedyColors.current
    val opacity by animateFloatAsState(appearance.opacity, lyricsTween(motionEnabled), label = "lyrics-row-opacity")
    val blur by animateDpAsState(appearance.blur, lyricsTween(motionEnabled), label = "lyrics-row-blur")
    val scale by animateFloatAsState(appearance.scale, lyricsTween(motionEnabled), label = "lyrics-row-scale")
    // Browsing brightens unsung karaoke text along with the row.
    val dimming by animateFloatAsState(if (browsing) 0f else 1f, lyricsTween(motionEnabled), label = "lyrics-row-dimming")
    // Scale from the edge the text is aligned to, so it grows into the reserved inset.
    val trailing = group.lines[0].isDuet
    val baseUnsung = min(1f, 0.35f / max(opacity, 0.001f))
    val unsungAlpha = baseUnsung + (1f - baseUnsung) * (1f - dimming)
    Column(
        modifier
            .fillMaxWidth()
            .graphicsLayer {
                alpha = opacity
                scaleX = scale
                scaleY = scale
                transformOrigin = TransformOrigin(if (trailing) 1f else 0f, 0.5f)
            }
            .blur(blur, BlurredEdgeTreatment.Unbounded)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .semantics { selected = highlighted }
            .padding(vertical = 6.dp)
            .lyricScaleInset(trailing)
            .testTag("lyrics_line_$index"),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        group.lines.forEachIndexed { lineIndex, line ->
            LyricLineContent(
                line = line,
                auxiliary = auxiliary.getOrNull(lineIndex),
                choices = choices,
                styles = styles,
                color = colors.onPrimary,
                karaoke = hasWordTiming,
                time = time,
                unsungAlpha = unsungAlpha,
                glowEnabled = glowEnabled,
            )
        }
    }
}

/** Translation and romanization picker (`LyricsAuxiliaryMenu`); choosing the selected option clears it. */
@Composable
private fun LyricsAuxiliaryMenuButton(
    tracks: LyricsAuxiliaryTracks,
    choices: LyricsAuxiliaryChoices,
    hazeState: HazeState?,
    onChoicesChange: (LyricsAuxiliaryChoices) -> Unit,
) {
    val colors = LocalAirmedyColors.current
    var expanded by remember { mutableStateOf(false) }
    val active = tracks.hasSelection(choices)
    val label = stringResource(R.string.player_lyrics_auxiliary_menu)
    AnchoredPopupMenu(
        expanded = expanded,
        onDismissRequest = { expanded = false },
        width = 272.dp,
        offset = DpOffset(x = (-8).dp, y = 8.dp),
        hazeState = hazeState,
        anchor = {
            AirmedyIconButton(
                symbol = MaterialSymbols.Translate,
                label = label,
                onClick = { expanded = true },
                variant = AirmedyIconButtonVariant.Glass,
                tint = if (active) colors.playerBackdrop.copy(alpha = 0.72f) else colors.onPrimary,
                glassColor = if (active) sliderFilledTrackColor(colors, false) else fullScreenSecondaryControlBackground(colors),
                showGlassBorder = false,
                circleSize = 48.dp,
                iconSize = 20.dp,
                modifier = Modifier.testTag("lyrics_auxiliary_menu").semantics { selected = active },
            )
        },
    ) {
        // Same rows as the track context menu: a section icon leads each option,
        // a divider separates romanizations from translations, and a check marks the choice.
        val romanization = stringResource(R.string.player_lyrics_auxiliary_romanization)
        val translation = stringResource(R.string.player_lyrics_auxiliary_translation)
        val romanizations = tracks.romanizations.map { id ->
            auxiliaryEntry(auxiliaryTrackName(id), romanization, MaterialSymbols.Abc, id == choices.romanization) {
                expanded = false
                onChoicesChange(choices.copy(romanization = if (choices.romanization == id) null else id))
            }
        }
        val translations = tracks.translations.map { id ->
            auxiliaryEntry(auxiliaryTrackName(id), translation, MaterialSymbols.Translate, id == choices.translation) {
                expanded = false
                onChoicesChange(choices.copy(translation = if (choices.translation == id) null else id))
            }
        }
        ContextActionMenu(
            buildList {
                addAll(romanizations)
                if (romanizations.isNotEmpty() && translations.isNotEmpty()) add(ContextActionMenuEntry.Divider)
                addAll(translations)
            },
        )
    }
}

private fun auxiliaryEntry(
    name: String,
    section: String,
    symbol: String,
    selected: Boolean,
    onClick: () -> Unit,
) = ContextActionMenuEntry.Action(
    label = name,
    symbol = symbol,
    selected = selected,
    accessibilityLabel = "$section, $name",
    onClick = onClick,
)

@Composable
private fun auxiliaryTrackName(id: LyricsAuxiliaryTrackId): String = when (id) {
    is LyricsAuxiliaryTrackId.Language -> {
        val display = Locale.forLanguageTag(id.code).getDisplayName(Locale.getDefault())
        display.takeIf { it.isNotBlank() && it != id.code }?.replaceFirstChar { it.titlecase(Locale.getDefault()) } ?: id.code
    }
    is LyricsAuxiliaryTrackId.Untagged -> stringResource(R.string.player_lyrics_auxiliary_option_number, id.number)
}
