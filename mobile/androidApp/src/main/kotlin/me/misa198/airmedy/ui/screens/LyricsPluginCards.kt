package me.misa198.airmedy.ui.screens

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.AbsoluteAlignment
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import me.misa198.airmedy.R
import me.misa198.airmedy.lyrics.LyricsFormat
import me.misa198.airmedy.lyrics.LyricsPluginPreferences
import me.misa198.airmedy.lyrics.LyricsPluginSettingsAction
import me.misa198.airmedy.lyrics.LyricsPluginSettingsFailure
import me.misa198.airmedy.lyrics.LyricsPluginSettingsState
import me.misa198.airmedy.ui.components.ActionListDivider
import me.misa198.airmedy.ui.components.ActionListDividerStyle
import me.misa198.airmedy.ui.components.AirmedyDialog
import me.misa198.airmedy.ui.components.LabeledCard
import me.misa198.airmedy.ui.components.MaterialSymbol
import me.misa198.airmedy.ui.components.MaterialSymbols
import me.misa198.airmedy.ui.theme.LocalAirmedyColors

@Composable
internal fun LyricsPluginCards(
    state: LyricsPluginSettingsState,
    onAction: (LyricsPluginSettingsAction) -> Unit,
    onInstall: () -> Unit,
) {
    val preferences = state.preferences
    if (state.failure == LyricsPluginSettingsFailure.Install) {
        AirmedyDialog(
            title = stringResource(R.string.lyrics_plugins_install),
            description = stringResource(R.string.lyrics_plugins_install_error),
            dismissLabel = stringResource(R.string.close),
            onDismiss = { onAction(LyricsPluginSettingsAction.DismissInstallError) },
        )
    }
    val error = when (state.failure) {
        LyricsPluginSettingsFailure.Load -> R.string.lyrics_plugins_load_error
        LyricsPluginSettingsFailure.Save -> R.string.lyrics_plugins_save_error
        LyricsPluginSettingsFailure.Install, null -> null
    }
    if (error != null) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                stringResource(error),
                modifier = Modifier.weight(1f),
                color = LocalAirmedyColors.current.textMuted,
            )
            if (preferences == null || state.failure == LyricsPluginSettingsFailure.Load) {
                TextButton(onClick = { onAction(LyricsPluginSettingsAction.Reload) }) {
                    Text(stringResource(R.string.lyrics_plugins_retry))
                }
            }
        }
    }
    if (preferences == null) {
        if (error == null) {
            Box(Modifier.fillMaxWidth().padding(12.dp), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(Modifier.size(24.dp))
            }
        }
        return
    }
    ReorderableLyricsCard(
        label = stringResource(R.string.lyrics_plugin_providers),
        rows = preferences.providers.map { provider ->
            val info = state.providers[provider.id]
            val bundled = provider.id in LyricsPluginPreferences.bundledIds
            val kind = stringResource(if (bundled) R.string.lyrics_plugin_bundled else R.string.lyrics_plugin_installed)
            PluginRow(provider.id, info?.name ?: provider.id, provider.enabled, removable = !bundled,
                detail = listOfNotNull(kind, info?.version).joinToString(" · "), homepage = info?.homepage)
        },
        enabled = !state.busy,
        onToggle = { id, value -> onAction(LyricsPluginSettingsAction.ToggleProvider(id, value)) },
        onMove = { id, to -> onAction(LyricsPluginSettingsAction.MoveProvider(id, to)) },
        onRemove = { id -> onAction(LyricsPluginSettingsAction.RemoveProvider(id)) },
    ) {
        if (preferences.providers.isNotEmpty()) ActionListDivider(ActionListDividerStyle.FullWidth)
        val colors = LocalAirmedyColors.current
        val tint = if (state.busy) colors.textMuted else colors.primary
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 56.dp)
                .clickable(enabled = !state.busy, role = Role.Button, onClick = onInstall)
                .padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(stringResource(R.string.lyrics_plugins_install), style = MaterialTheme.typography.bodyLarge, color = tint)
        }
    }
    ReorderableLyricsCard(
        label = stringResource(R.string.lyrics_plugin_formats),
        rows = preferences.formats.map { format ->
            val name = when (format) {
                LyricsFormat.LQE -> stringResource(R.string.lyrics_format_lqe)
                LyricsFormat.LYS -> stringResource(R.string.lyrics_format_lys)
                LyricsFormat.YRC -> stringResource(R.string.lyrics_format_yrc)
                LyricsFormat.QRC -> stringResource(R.string.lyrics_format_qrc)
                LyricsFormat.LYL -> stringResource(R.string.lyrics_format_lyl)
                LyricsFormat.PLAIN_TEXT -> stringResource(R.string.lyrics_format_plain_text)
                else -> format.name
            }
            val extension = if (format == LyricsFormat.PLAIN_TEXT) "txt" else format.name.lowercase()
            PluginRow(format, "$name (.$extension)")
        },
        enabled = !state.busy,
        onMove = { format, to -> onAction(LyricsPluginSettingsAction.MoveFormat(format, to)) },
    )
}

private data class PluginRow<T>(
    val id: T,
    val name: String,
    val checked: Boolean = true,
    val removable: Boolean = false,
    val detail: String? = null,
    val homepage: String? = null,
)

@Composable
private fun <T> ReorderableLyricsCard(
    label: String,
    rows: List<PluginRow<T>>,
    enabled: Boolean,
    onToggle: ((T, Boolean) -> Unit)? = null,
    onMove: (T, Int) -> Unit,
    onRemove: (T) -> Unit = {},
    footer: @Composable () -> Unit = {},
) {
    val colors = LocalAirmedyColors.current
    val uriHandler = LocalUriHandler.current
    val latestOnMove by rememberUpdatedState(onMove)
    LabeledCard(label = label) {
        key(rows.map { it.id }) {
            val heights = remember { mutableStateMapOf<T, Int>() }
            var drag by remember { mutableStateOf<LyricsRowDrag?>(null) }
            var revealedId by remember { mutableStateOf<T?>(null) }
            LaunchedEffect(enabled) {
                if (!enabled) {
                    drag = null
                    revealedId = null
                }
            }
            rows.forEachIndexed { index, row ->
                val activeDrag = drag
                val dragging = activeDrag?.from == index
                val displaced by animateFloatAsState(activeDrag?.displacement(index) ?: 0f, tween(180))
                val homepageLabel = stringResource(R.string.lyrics_plugin_open_homepage, row.name)
                val gripLabel = stringResource(R.string.lyrics_plugin_reorder, row.name)
                val moveUp = stringResource(R.string.lyrics_plugin_move_up)
                val moveDown = stringResource(R.string.lyrics_plugin_move_down)
                val delete = stringResource(R.string.equalizer_profile_delete)
                val canMove = enabled && rows.size > 1
                val canRemove = row.removable && enabled && activeDrag == null
                val remove = {
                    revealedId = null
                    onRemove(row.id)
                }
                Column(
                    Modifier
                        .fillMaxWidth()
                        .onSizeChanged { heights[row.id] = it.height }
                        .zIndex(if (dragging) 1f else 0f)
                        .graphicsLayer {
                            translationY = if (dragging) activeDrag.delta else displaced
                        }
                        .background(colors.card),
                ) {
                    LyricsPluginSwipeRow(
                        enabled = canRemove,
                        revealed = canRemove && revealedId == row.id,
                        onReveal = { reveal ->
                            if (reveal) revealedId = row.id
                            else if (revealedId == row.id) revealedId = null
                        },
                        onRemove = remove,
                    ) { modifier ->
                        Row(
                            modifier = modifier.heightIn(min = 56.dp).padding(start = 16.dp, end = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            Column(Modifier.weight(1f).padding(end = 8.dp, top = 8.dp, bottom = 8.dp)) {
                                Text(row.name, style = MaterialTheme.typography.bodyLarge, color = colors.textMain)
                                row.detail?.let { detail ->
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Text(detail, style = MaterialTheme.typography.bodySmall, color = colors.textMuted,
                                            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                        row.homepage?.let { homepage ->
                                            Text(" · ", style = MaterialTheme.typography.bodySmall, color = colors.textMuted)
                                            Text(
                                                stringResource(R.string.lyrics_plugin_homepage),
                                                modifier = Modifier
                                                    .clickable(role = Role.Button) { runCatching { uriHandler.openUri(homepage) } }
                                                    .semantics { contentDescription = homepageLabel },
                                                style = MaterialTheme.typography.bodySmall,
                                                textDecoration = TextDecoration.Underline,
                                                color = colors.primary,
                                            )
                                        }
                                    }
                                }
                            }
                            if (onToggle != null) {
                                Switch(
                                    checked = row.checked,
                                    onCheckedChange = { onToggle(row.id, it) },
                                    enabled = enabled && activeDrag == null,
                                    modifier = Modifier.semantics { contentDescription = row.name },
                                )
                            }
                            Box(
                                Modifier
                                    .size(48.dp)
                                    .semantics {
                                        contentDescription = gripLabel
                                        customActions = buildList {
                                            if (canMove && activeDrag == null) {
                                                if (index > 0) add(CustomAccessibilityAction(moveUp) {
                                                    latestOnMove(row.id, index - 1)
                                                    true
                                                })
                                                if (index < rows.lastIndex) add(CustomAccessibilityAction(moveDown) {
                                                    latestOnMove(row.id, index + 1)
                                                    true
                                                })
                                            }
                                            if (canRemove) add(CustomAccessibilityAction(delete) {
                                                remove()
                                                true
                                            })
                                        }
                                    }
                                    .pointerInput(canMove) {
                                        if (!canMove) return@pointerInput
                                        detectVerticalDragGestures(
                                            onDragStart = {
                                                val sizes = rows.mapNotNull { heights[it.id] }
                                                if (sizes.size == rows.size) {
                                                    revealedId = null
                                                    drag = LyricsRowDrag(index, sizes.runningFold(0, Int::plus))
                                                }
                                            },
                                            onVerticalDrag = { _, amount -> drag = drag?.moveBy(amount) },
                                            onDragCancel = { drag = null },
                                            onDragEnd = {
                                                val target = drag?.target
                                                drag = null
                                                if (target != null && target != index) latestOnMove(row.id, target)
                                            },
                                        )
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                MaterialSymbol(
                                    MaterialSymbols.Menu,
                                    contentDescription = null,
                                    size = 24.dp,
                                    tint = if (dragging) colors.textMain else colors.textMuted,
                                )
                            }
                        }
                    }
                    if (index < rows.lastIndex) ActionListDivider(ActionListDividerStyle.FullWidth)
                    else Spacer(Modifier.height(1.dp))
                }
            }
        }
        footer()
    }
}

@Composable
private fun LyricsPluginSwipeRow(
    enabled: Boolean,
    revealed: Boolean,
    onReveal: (Boolean) -> Unit,
    onRemove: () -> Unit,
    content: @Composable (Modifier) -> Unit,
) {
    val colors = LocalAirmedyColors.current
    val density = LocalDensity.current
    val actionWidth = 112.dp * maxOf(1f, density.fontScale)
    val actionWidthPx = with(density) { actionWidth.toPx() }
    var dragOffset by remember { mutableStateOf<Float?>(null) }
    val latestOnReveal by rememberUpdatedState(onReveal)
    LaunchedEffect(enabled) { if (!enabled) dragOffset = null }
    val animatedOffset by animateFloatAsState(
        targetValue = dragOffset ?: if (revealed) actionWidthPx else 0f,
        animationSpec = if (dragOffset == null) tween(200) else snap(),
    )
    val offset = if (enabled) dragOffset ?: animatedOffset else 0f
    val latestOffset by rememberUpdatedState(offset)

    Box(
        Modifier.fillMaxWidth().clipToBounds().pointerInput(enabled, actionWidthPx) {
            if (!enabled) return@pointerInput
            detectHorizontalDragGestures(
                onDragStart = { dragOffset = latestOffset },
                onHorizontalDrag = { _, amount ->
                    dragOffset = ((dragOffset ?: 0f) - amount).coerceIn(0f, actionWidthPx)
                },
                onDragEnd = {
                    latestOnReveal((dragOffset ?: 0f) >= actionWidthPx / 2)
                    dragOffset = null
                },
                onDragCancel = { dragOffset = null },
            )
        },
    ) {
        content(Modifier.graphicsLayer { translationX = -offset }.background(colors.card))
        if (offset > 0f) {
            Box(Modifier.matchParentSize(), contentAlignment = AbsoluteAlignment.CenterRight) {
                Box(
                    modifier = Modifier
                        .width(actionWidth)
                        .fillMaxHeight()
                        .graphicsLayer { translationX = actionWidthPx - offset }
                        .background(colors.primary)
                        .clickable(enabled = revealed, role = Role.Button, onClick = onRemove)
                        .padding(horizontal = 8.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        stringResource(R.string.equalizer_profile_delete),
                        style = MaterialTheme.typography.labelLarge,
                        color = colors.onPrimary,
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }
}

private data class LyricsRowDrag(
    val from: Int,
    val edges: List<Int>,
    val delta: Float = 0f,
    val target: Int = from,
) {
    fun moveBy(amount: Float): LyricsRowDrag {
        val top = edges[from]
        val bottom = edges[from + 1]
        val offset = (delta + amount).coerceIn(-top.toFloat(), (edges.last() - bottom).toFloat())
        var destination = from
        while (destination > 0 && top + offset < midpoint(destination - 1)) destination--
        while (destination < edges.size - 2 && bottom + offset > midpoint(destination + 1)) destination++
        return copy(delta = offset, target = destination)
    }

    private fun midpoint(index: Int): Float = (edges[index] + edges[index + 1]) / 2f

    fun displacement(index: Int): Float {
        val height = (edges[from + 1] - edges[from]).toFloat()
        return when {
            index > from && index <= target -> -height
            index < from && index >= target -> height
            else -> 0f
        }
    }
}
