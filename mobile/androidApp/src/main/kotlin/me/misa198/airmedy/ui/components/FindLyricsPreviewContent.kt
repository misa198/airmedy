package me.misa198.airmedy.ui.components

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import me.misa198.airmedy.R
import me.misa198.airmedy.lyrics.LyricsPlaybackContent
import me.misa198.airmedy.lyrics.LyricsSearchResult
import me.misa198.airmedy.lyrics.PrepareLyrics
import me.misa198.airmedy.lyrics.formatLyricsSource
import me.misa198.airmedy.sync.LibraryTrack
import me.misa198.airmedy.ui.theme.LocalAirmedyColors

private data class LyricsPreview(val sourceLines: List<String>, val rendered: LyricsPlaybackContent?)

@Composable
private fun LyricsPreviewModePill(editor: Boolean, onEditorChanged: (Boolean) -> Unit, modifier: Modifier) {
    val colors = LocalAirmedyColors.current
    val selection by animateFloatAsState(
        targetValue = if (editor) 0f else 1f,
        animationSpec = tween(180),
        label = "lyrics-mode-selection",
    )
    Box(modifier.testTag("lyrics_preview_mode")) {
        Box(
            Modifier.matchParentSize().padding(vertical = 7.dp)
                .background(colors.textMain.copy(alpha = 0.06f), CircleShape),
        )
        Row(
            Modifier.width(IntrinsicSize.Max).padding(horizontal = 3.dp).selectableGroup()
                .drawBehind {
                    val inset = 10.dp.toPx()
                    val width = size.width / 2f
                    val height = size.height - inset * 2f
                    val position = if (layoutDirection == LayoutDirection.Ltr) selection else 1f - selection
                    drawRoundRect(
                        color = colors.textMain.copy(alpha = 0.12f),
                        topLeft = Offset(width * position, inset),
                        size = Size(width, height),
                        cornerRadius = CornerRadius(height / 2f),
                    )
                },
        ) {
            for (showEditor in listOf(true, false)) {
                val selected = editor == showEditor
                val interaction = remember { MutableInteractionSource() }
                val focused by interaction.collectIsFocusedAsState()
                Box(
                    Modifier.weight(1f).heightIn(min = 48.dp)
                        .selectable(
                            selected = selected,
                            role = Role.Tab,
                            interactionSource = interaction,
                            indication = null,
                            onClick = { onEditorChanged(showEditor) },
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    if (focused) {
                        Box(Modifier.matchParentSize().padding(vertical = 10.dp).border(1.dp, colors.textMuted, CircleShape))
                    }
                    Text(
                        stringResource(if (showEditor) R.string.find_lyrics_mode_editor else R.string.find_lyrics_mode_preview),
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 12.dp),
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                        color = if (selected) colors.textMain else colors.textMuted,
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }
}

@Composable
internal fun FindLyricsPreviewContent(
    track: LibraryTrack,
    lyric: LyricsSearchResult,
    onSelected: suspend (String, LyricsSearchResult) -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val colors = LocalAirmedyColors.current
    val density = LocalDensity.current
    val topSafeInset = with(density) { WindowInsets.statusBars.getTop(this).toDp() }
    var editor by rememberSaveable { mutableStateOf(true) }
    val preview by produceState<LyricsPreview?>(null, lyric.lyric) {
        value = withContext(Dispatchers.Default) {
            LyricsPreview(formatLyricsSource(lyric.lyric).lines(), runCatching { PrepareLyrics(lyric.lyric) }.getOrNull())
        }
    }
    var saving by remember(lyric) { mutableStateOf(false) }
    var saveFailed by remember(lyric) { mutableStateOf(false) }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        Column(
            Modifier.fillMaxWidth().height(trackInfoMaxContentHeight(maxHeight, topSafeInset))
                .padding(start = 20.dp, end = 20.dp, bottom = 12.dp),
        ) {
            LyricsPreviewModePill(
                editor = editor,
                onEditorChanged = { editor = it },
                modifier = Modifier.align(Alignment.End).padding(bottom = 4.dp),
            )
            key(editor) {
                LyricsPreviewBody(preview, editor, Modifier.weight(1f).fillMaxWidth())
            }
            LyricsCreditText(
                lyric.lyric.credit,
                style = MaterialTheme.typography.bodySmall,
                color = colors.textMuted,
                modifier = Modifier.padding(vertical = 8.dp),
            )
            if (saveFailed) Text(stringResource(R.string.find_lyrics_save_failed), color = colors.textMuted)
            AirmedyPillButton(
                label = stringResource(R.string.find_lyrics_select),
                onClick = {
                    saving = true
                    saveFailed = false
                    scope.launch {
                        try {
                            onSelected(track.id, lyric)
                            onDismiss()
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            saveFailed = true
                        } finally {
                            saving = false
                        }
                    }
                },
                variant = AirmedyPillButtonVariant.Primary,
                modifier = Modifier.padding(vertical = 12.dp),
                enabled = preview?.rendered != null && !saving,
            )
        }
    }
}

@Composable
private fun LyricsPreviewBody(preview: LyricsPreview?, editor: Boolean, modifier: Modifier) {
    val colors = LocalAirmedyColors.current
    if (preview == null) {
        Box(modifier, contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        return
    }

    SelectionContainer(modifier) {
        if (editor) {
            LyricsSourceEditor(preview.sourceLines)
        } else {
            val body = MaterialTheme.typography.bodyMedium
            val auxiliary = MaterialTheme.typography.bodySmall
            LazyColumn(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                when (val content = preview.rendered) {
                    is LyricsPlaybackContent.Plain -> item { Text(content.text, style = body, color = colors.textMain) }
                    is LyricsPlaybackContent.Timed -> items(content.timeline.groups.flatMap { it.lines }) { line ->
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(line.text, style = body, color = colors.textMain)
                            if (line.displayRomanization.isNotBlank()) Text(line.displayRomanization, style = auxiliary, color = colors.textMuted)
                            if (line.translatedLyric.isNotBlank()) Text(line.translatedLyric, style = auxiliary, color = colors.textMuted)
                        }
                    }
                    null -> item { Text(stringResource(R.string.player_lyrics_invalid), style = body, color = colors.textMuted) }
                }
            }
        }
    }
}

@Composable
private fun LyricsSourceEditor(lines: List<String>) {
    val colors = LocalAirmedyColors.current
    val editorStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace)
    val digits = lines.size.toString().length
    val horizontalScroll = rememberScrollState()
    val density = LocalDensity.current
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        BoxWithConstraints(Modifier.fillMaxWidth().testTag("lyrics_source_editor")) {
            var widest by remember(lines, maxWidth, density) { mutableStateOf(maxWidth) }
            LazyColumn(
                Modifier.fillMaxWidth()
                    .horizontalScroll(horizontalScroll)
                    .widthIn(min = widest)
                    // Keep the scroll range when a long line leaves the vertical viewport.
                    .onSizeChanged { widest = maxOf(widest, with(density) { it.width.toDp() }) },
            ) {
                itemsIndexed(lines) { index, line ->
                    Row {
                        DisableSelection {
                            Text(
                                (index + 1).toString().padStart(digits),
                                Modifier.zIndex(1f)
                                    .offset { IntOffset(horizontalScroll.value, 0) }
                                    .background(colors.glassOpaque)
                                    .padding(end = 12.dp),
                                style = editorStyle,
                                color = colors.textMuted,
                            )
                        }
                        Text(line, style = editorStyle, softWrap = false, color = colors.textMain)
                    }
                }
            }
        }
    }
}
