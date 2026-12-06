package me.misa198.airmedy.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import me.misa198.airmedy.ui.theme.LocalAirmedyColors

internal val DefaultIconTileSize = 28.dp

@Composable
internal fun IconTile(
    symbol: String,
    tint: Color,
    modifier: Modifier = Modifier,
    size: Dp = DefaultIconTileSize,
) {
    IconTile(tint = tint, modifier = modifier, size = size) {
        val glyphSize = with(LocalDensity.current) { (size * 0.65f).toSp().value.dp }
        MaterialSymbol(
            symbol = symbol,
            size = glyphSize,
            tint = LocalAirmedyColors.current.onPrimary,
            modifier = Modifier.clearAndSetSemantics {},
        )
    }
}

@Composable
internal fun IconTile(
    tint: Color,
    modifier: Modifier = Modifier,
    size: Dp = DefaultIconTileSize,
    content: @Composable () -> Unit,
) {
    val shape = RoundedCornerShape(size * 0.26f)
    val background = Brush.verticalGradient(
        listOf(lerp(tint, Color.White, 0.035f), lerp(tint, Color.Black, 0.035f)),
    )
    val edge = Brush.verticalGradient(
        listOf(Color.White.copy(alpha = 0.32f), Color.Transparent, Color.Black.copy(alpha = 0.16f)),
    )
    Box(
        modifier = modifier
            .size(size)
            .clip(shape)
            .background(background)
            .border(0.5.dp, edge, shape),
        contentAlignment = Alignment.Center,
    ) { content() }
}
