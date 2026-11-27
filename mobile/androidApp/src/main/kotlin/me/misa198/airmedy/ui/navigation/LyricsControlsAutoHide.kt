package me.misa198.airmedy.ui.navigation

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import kotlinx.coroutines.delay

internal const val LyricsControlsAutoHideDelayMs = 5_000L

/** Milliseconds left before idle controls collapse; never negative. */
internal fun lyricsControlsAutoHideRemainingMs(lastInteractionNanos: Long, nowNanos: Long): Long =
    (LyricsControlsAutoHideDelayMs - (nowNanos - lastInteractionNanos) / 1_000_000L).coerceAtLeast(0L)

/**
 * Phone Lyrics collapses the fullscreen controls after [LyricsControlsAutoHideDelayMs] without
 * any pointer input on them. The interaction time is a plain field so pointer moves do not recompose.
 */
@Stable
internal class LyricsControlsAutoHideState(private val clock: () -> Long = System::nanoTime) {
    var collapsed by mutableStateOf(false)
        private set
    var pointerDown by mutableStateOf(false)
        private set
    private var lastInteractionNanos = clock()

    fun onControlsPointerEvent(pressed: Boolean) {
        lastInteractionNanos = clock()
        if (pointerDown != pressed) pointerDown = pressed
    }

    fun reveal() {
        lastInteractionNanos = clock()
        collapsed = false
    }

    internal fun restartTimer() {
        lastInteractionNanos = clock()
    }

    internal fun remainingMs(): Long = lyricsControlsAutoHideRemainingMs(lastInteractionNanos, clock())

    internal fun collapse() {
        collapsed = true
    }

    internal fun expand() {
        collapsed = false
        pointerDown = false
    }
}

/** Runs the idle timer only while [enabled]; disabling it always expands the controls again. */
@Composable
internal fun LyricsControlsAutoHideEffect(state: LyricsControlsAutoHideState, enabled: Boolean) {
    LaunchedEffect(state, enabled, state.pointerDown, state.collapsed) {
        if (!enabled) {
            state.expand()
            return@LaunchedEffect
        }
        if (state.pointerDown || state.collapsed) return@LaunchedEffect
        state.restartTimer()
        while (true) {
            val remaining = state.remainingMs()
            if (remaining <= 0L) {
                state.collapse()
                return@LaunchedEffect
            }
            delay(remaining)
        }
    }
}

/** Observes, without consuming, every pointer event inside the controls cluster. */
internal fun Modifier.lyricsControlsInteraction(state: LyricsControlsAutoHideState): Modifier =
    pointerInput(state) {
        awaitPointerEventScope {
            while (true) {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                state.onControlsPointerEvent(event.changes.any { it.pressed })
            }
        }
    }
