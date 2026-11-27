package me.misa198.airmedy.ui.navigation

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.BlurredEdgeTreatment
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import me.misa198.airmedy.R
import me.misa198.airmedy.lyrics.LyricLine
import me.misa198.airmedy.lyrics.LyricWord
import me.misa198.airmedy.lyrics.LyricsAuxiliaryChoices
import me.misa198.airmedy.lyrics.LyricsAuxiliaryTracks
import me.misa198.airmedy.lyrics.LyricsInterlude
import me.misa198.airmedy.lyrics.LyricsTimeline
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sign

internal const val LyricsMotionDurationMs = 320
internal val LyricsMotionEasing = CubicBezierEasing(0.4f, 0f, 0.2f, 1f)

/** Distance-based row emphasis shared with the macOS fullscreen lyrics (`FullscreenLyricAppearance`). */
internal data class LyricRowAppearance(val opacity: Float, val blur: Dp, val scale: Float) {
    companion object {
        const val ActiveScale = 1.06f

        /** Interludes sit between groups and count as a neighbouring row on either side. */
        fun distance(row: LyricsTimeline.Row, focus: LyricsTimeline.Row?): Int {
            fun position(value: LyricsTimeline.Row) = when (value) {
                is LyricsTimeline.Row.Group -> value.index * 2
                is LyricsTimeline.Row.Interlude -> value.gap.nextGroupIndex * 2 - 1
            }
            return (abs(position(row) - position(focus ?: LyricsTimeline.Row.Group(-1))) + 1) / 2
        }

        fun of(distance: Int, highlighted: Boolean, browsing: Boolean, enhanced: Boolean): LyricRowAppearance {
            val value = abs(distance)
            val emphasized = highlighted || browsing
            val blur = min(6f, min(value, 3).toFloat() + max(0, value - 3) * 0.5f)
            return LyricRowAppearance(
                opacity = if (emphasized) 1f else listOf(1f, 0.25f, 0.15f, 0.1f)[min(value, 3)],
                blur = if (emphasized) 0.dp else blur.dp,
                scale = if (highlighted && !browsing && !enhanced) ActiveScale else 1f,
            )
        }
    }
}

/**
 * Critically damped follow motion (unit mass, stiffness 100, damping 20) ported from macOS `LyricsLineSpring`.
 * Rows aim slightly past zero and stop there, so they arrive with some speed and never rebound.
 */
internal class LyricsLineSpring(private val maximumArrivalBiasPx: Float) {
    private class Pose(val position: Double, val velocity: Double) {
        fun sample(seconds: Double): Pose {
            val decay = exp(-10 * seconds)
            val coefficient = velocity + 10 * position
            return Pose(decay * (position + coefficient * seconds), decay * (velocity - 10 * coefficient * seconds))
        }
    }

    private inner class Motion(position: Double, velocity: Double, val start: Double) {
        val target = -sign(position) * min(maximumArrivalBiasPx.toDouble(), abs(position) * 0.04)
        private val pose = Pose(position - target, velocity)

        fun sample(time: Double): Pose {
            if (time - start >= 1.2) return Pose(0.0, 0.0)
            val relative = pose.sample(max(0.0, time - start))
            val position = relative.position + target
            // Stop at zero rather than continuing toward the virtual target.
            if (position * target >= 0) return Pose(0.0, 0.0)
            return Pose(position, relative.velocity)
        }
    }

    private var motions: Map<String, Motion> = emptyMap()
    var endTime: Double? = null
        private set

    fun offset(row: String, time: Double): Float = motions[row]?.sample(time)?.position?.toFloat() ?: 0f

    fun move(rows: List<String>, reference: String, delta: Double, time: Double) {
        val referenceIndex = rows.indexOf(reference)
        if (abs(delta) < 0.5 || referenceIndex < 0) return
        val retargeting = endTime?.let { time < it } ?: false
        val next = mutableMapOf<String, Motion>()
        for ((index, row) in rows.withIndex()) {
            val previous = if (retargeting) motions[row] else null
            val pose = previous?.sample(time) ?: Pose(0.0, 0.0)
            val steps = if (delta >= 0) index - referenceIndex else referenceIndex - index
            val delay = if (retargeting) max(0.0, (previous?.start ?: time) - time) else min(4, max(0, steps)) * 0.05
            val position = pose.position + delta
            // Retain only momentum that approaches the new target without crossing it.
            val velocity = min(max(pose.velocity, min(0.0, -10 * position)), max(0.0, -10 * position))
            next[row] = Motion(position, velocity, time + delay)
        }
        motions = next
        endTime = next.values.maxOfOrNull { it.start + 1.2 }
    }

    fun stop() {
        motions = emptyMap()
        endTime = null
    }
}

/**
 * Reserves the width the active scale needs on the side opposite the alignment (macOS
 * `LyricsRowEffects` scale inset), so a row scaled from its aligned edge stays inside the panel
 * and wraps the same whether or not it is active.
 */
internal fun Modifier.lyricScaleInset(trailing: Boolean): Modifier = layout { measurable, constraints ->
    if (!constraints.hasBoundedWidth) {
        val placeable = measurable.measure(constraints)
        return@layout layout(placeable.width, placeable.height) { placeable.place(0, 0) }
    }
    val width = constraints.maxWidth
    val inset = (width - width / LyricRowAppearance.ActiveScale).roundToInt()
    val placeable = measurable.measure(constraints.copy(minWidth = 0, maxWidth = (width - inset).coerceAtLeast(0)))
    layout(width, placeable.height) { placeable.place(if (trailing) width - placeable.width else 0, 0) }
}

internal data class LyricTextStyles(val main: TextStyle) {
    fun line(isBG: Boolean): TextStyle = if (isBG) main.copy(fontSize = main.fontSize * 0.6f, lineHeight = main.lineHeight * 0.6f) else main
    fun romanization(line: TextStyle): TextStyle =
        line.copy(fontSize = line.fontSize * 0.5f, lineHeight = line.lineHeight * 0.5f, fontWeight = FontWeight.Normal)
    val subline: TextStyle get() = main.copy(fontSize = main.fontSize * 0.6f, lineHeight = main.lineHeight * 0.6f)

    /** Untimed lyrics stay larger than the macOS 50% so they remain readable on a phone. */
    val plain: TextStyle get() = main.copy(fontSize = main.fontSize * 0.75f, lineHeight = main.lineHeight * 0.75f, fontWeight = FontWeight.Medium)
    val credit: TextStyle get() = main.copy(fontSize = main.fontSize * 0.7f, lineHeight = main.lineHeight * 0.7f, fontWeight = FontWeight.Normal)
}

/** One lyric line with its selected romanization and translation, as macOS `PlaybackLyricLine` draws it fullscreen. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun LyricLineContent(
    line: LyricLine,
    auxiliary: LyricsAuxiliaryTracks.Line?,
    choices: LyricsAuxiliaryChoices,
    styles: LyricTextStyles,
    color: Color,
    karaoke: Boolean,
    time: Double,
    unsungAlpha: Float,
    glowEnabled: Boolean,
) {
    val style = styles.line(line.isBG)
    val romanizationStyle = styles.romanization(style)
    val textAlign = if (line.isDuet) TextAlign.End else TextAlign.Start
    val romanization = auxiliary?.romanization(choices)
    val aligned = romanization?.alignedWords.orEmpty()
    val hasAlignedRomanization = aligned.size == line.words.size && aligned.any(String::isNotEmpty)
    Column(
        Modifier.fillMaxWidth(),
        horizontalAlignment = if (line.isDuet) Alignment.End else Alignment.Start,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (hasAlignedRomanization && romanization != null) {
            val spacing = with(LocalDensity.current) { (style.fontSize / 4).toDp() }
            FlowRow(
                horizontalArrangement = if (line.isDuet) Arrangement.End else Arrangement.Start,
                verticalArrangement = Arrangement.spacedBy(3.dp),
                modifier = Modifier.semantics { contentDescription = "${line.text}, ${romanization.text}" },
            ) {
                line.words.forEachIndexed { index, original ->
                    val word = LyricWord(original.startTime, original.endTime, original.word.trim())
                    val pronunciation = LyricWord(word.startTime, word.endTime, aligned[index].ifEmpty { " " })
                    Column(
                        Modifier.padding(end = if (original.word.lastOrNull()?.isWhitespace() == true) spacing else 0.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        LyricWordsText(listOf(word), style, color, karaoke, time, unsungAlpha, glowEnabled, TextAlign.Start)
                        Box(Modifier.graphicsLayer { alpha = 0.8f }) {
                            LyricWordsText(listOf(pronunciation), romanizationStyle, color, karaoke, time, unsungAlpha, false, TextAlign.Start)
                        }
                    }
                }
            }
        } else {
            LyricWordsText(line.words, style, color, karaoke, time, unsungAlpha, glowEnabled, textAlign)
        }
        val lineRomanization = if (hasAlignedRomanization) null else romanization?.text
        lineRomanization?.let {
            Text(it, style = romanizationStyle, color = color.copy(alpha = 0.8f), textAlign = textAlign)
        }
        auxiliary?.translation(choices)?.let {
            Text(it, style = styles.subline, color = color.copy(alpha = 0.8f), textAlign = textAlign)
        }
    }
}

@Composable
private fun LyricWordsText(
    words: List<LyricWord>,
    style: TextStyle,
    color: Color,
    karaoke: Boolean,
    time: Double,
    unsungAlpha: Float,
    glowEnabled: Boolean,
    textAlign: TextAlign,
) {
    if (karaoke) {
        KaraokeLyricsText(words, time, style, color, unsungAlpha, glowEnabled, textAlign)
    } else {
        Text(words.joinToString("") { it.word }, style = style, color = color, textAlign = textAlign)
    }
}

/** Per-line pieces of one word, in reading order, with their share of the word's sweep. */
private class KaraokeFragment(val line: Int, val left: Float, val width: Float, val offset: Float)

private class KaraokeWordLayout(val startTime: Int, val endTime: Int, val fragments: List<KaraokeFragment>, val total: Float)

/**
 * Words plus one vertical band per visual line. Bands tile the whole plane: the first and last
 * extend without limit and inner boundaries sit below each line's descenders, so tails such as
 * `g`, `y` and stacked diacritics always fall inside their own line's sweep.
 */
private class KaraokeLayout(val words: List<KaraokeWordLayout>, val bandTops: FloatArray, val bandBottoms: FloatArray) {
    /** Sung region: on each line, everything left of the furthest sung point. */
    fun sungPath(time: Double, only: KaraokeWordLayout? = null): Path {
        val splits = FloatArray(bandTops.size) { Float.NaN }
        val starts = FloatArray(bandTops.size) { -KaraokeUnbounded }
        for (word in if (only != null) listOf(only) else words) {
            val progress = LyricsTimeline.wordProgress(word.startTime, word.endTime, time).toFloat()
            if (progress <= 0f) continue
            val filled = word.total * progress
            for (fragment in word.fragments) {
                val width = (filled - fragment.offset).coerceIn(0f, fragment.width)
                if (width <= 0f) break
                val split = fragment.left + width
                splits[fragment.line] = if (splits[fragment.line].isNaN()) split else max(splits[fragment.line], split)
                // A single word's glow starts at that word, not at the line start.
                if (only != null && starts[fragment.line] == -KaraokeUnbounded) starts[fragment.line] = fragment.left
            }
        }
        val path = Path()
        for (line in splits.indices) {
            val split = splits[line]
            if (split.isNaN()) continue
            path.addRect(Rect(starts[line], bandTops[line], split, bandBottoms[line]))
        }
        return path
    }
}

private const val KaraokeUnbounded = 100_000f

private fun karaokeLayout(layout: TextLayoutResult, words: List<LyricWord>, descent: Float): KaraokeLayout {
    val textLength = layout.layoutInput.text.length
    var cursor = 0
    val wordLayouts = words.map { word ->
        val start = cursor
        val end = min(textLength, start + word.word.length)
        cursor = end
        val byLine = linkedMapOf<Int, Pair<Float, Float>>()
        for (index in start until end) {
            val box = layout.getBoundingBox(index)
            val line = layout.getLineForOffset(index)
            val current = byLine[line]
            byLine[line] = if (current == null) box.left to box.right else min(current.first, box.left) to max(current.second, box.right)
        }
        var offset = 0f
        val fragments = byLine.map { (line, range) ->
            val width = range.second - range.first
            KaraokeFragment(line, range.first, width, offset).also { offset += width }
        }
        KaraokeWordLayout(word.startTime, word.endTime, fragments, offset)
    }
    val lines = layout.lineCount
    val boundaries = FloatArray(max(0, lines - 1)) { line ->
        layout.getLineBaseline(line) + descent
    }
    return KaraokeLayout(
        wordLayouts,
        FloatArray(lines) { if (it == 0) -KaraokeUnbounded else boundaries[it - 1] },
        FloatArray(lines) { if (it == lines - 1) KaraokeUnbounded else boundaries[it] },
    )
}

/** Horizontal karaoke sweep per timed word, matching macOS `KaraokeLyricsText`. */
@Composable
private fun KaraokeLyricsText(
    words: List<LyricWord>,
    time: Double,
    style: TextStyle,
    color: Color,
    unsungAlpha: Float,
    glowEnabled: Boolean,
    textAlign: TextAlign,
) {
    val text = remember(words) { words.joinToString("") { it.word } }
    var layout by remember(text) { mutableStateOf<TextLayoutResult?>(null) }
    val descent = with(LocalDensity.current) { (style.fontSize * 0.3f).toPx() }
    val karaoke = remember(layout, words, descent) { layout?.let { karaokeLayout(it, words, descent) } }
    Box(Modifier.testTag("lyrics_karaoke")) {
        if (glowEnabled && karaoke != null) {
            val radius = with(LocalDensity.current) { (style.fontSize * 0.12f).toDp() }
            Text(
                text, style = style, color = color, textAlign = textAlign,
                overflow = TextOverflow.Visible,
                modifier = Modifier
                    .testTag("lyrics_karaoke_glow")
                    .blur(radius, BlurredEdgeTreatment.Unbounded)
                    .drawWithContent {
                        for (word in karaoke.words) {
                            val glow = karaokeWordGlow(word.startTime, word.endTime, time)
                            if (glow <= 0f) continue
                            val path = karaoke.sungPath(time, only = word)
                            if (path.isEmpty) continue
                            drawIntoCanvas { canvas ->
                                canvas.saveLayer(Rect(Offset.Zero, size).inflate(size.height), Paint().apply { alpha = glow * 0.42f })
                                clipPath(path) { this@drawWithContent.drawContent() }
                                canvas.restore()
                            }
                        }
                    },
            )
        }
        Text(
            text, style = style, color = color.copy(alpha = color.alpha * unsungAlpha), textAlign = textAlign,
            overflow = TextOverflow.Visible,
            onTextLayout = { layout = it },
            modifier = Modifier.drawWithContent {
                // Keep the regions disjoint so translucent text never doubles in brightness.
                if (karaoke == null) drawContent() else clipPath(karaoke.sungPath(time), ClipOp.Difference) { this@drawWithContent.drawContent() }
            },
        )
        Text(
            text, style = style, color = color, textAlign = textAlign,
            overflow = TextOverflow.Visible,
            modifier = Modifier.drawWithContent {
                if (karaoke != null) clipPath(karaoke.sungPath(time)) { this@drawWithContent.drawContent() }
            },
        )
    }
}

internal fun karaokeWordGlow(startTime: Int, endTime: Int, milliseconds: Double): Float {
    if (endTime <= startTime) return 0f
    fun smooth(value: Double): Double {
        val t = value.coerceIn(0.0, 1.0)
        return t * t * (3 - 2 * t)
    }
    return (smooth((milliseconds - startTime) / min(180.0, (endTime - startTime).toDouble())) *
        (1 - smooth((milliseconds - endTime) / 500))).toFloat()
}

/** Three countdown dots for a long instrumental gap (`LyricsInterludeDots`). */
@Composable
internal fun LyricsInterludeDots(
    gap: LyricsInterlude,
    milliseconds: Double,
    browsing: Boolean,
    duet: Boolean,
    dotSize: Dp,
    color: Color,
    rowOpacity: Float,
    motionEnabled: Boolean,
) {
    val litScale = 1.15f
    // Let the row own distance fading, as it does for unsung karaoke text.
    val idleOpacity = min(1f, 0.35f / max(rowOpacity, 0.001f))
    val description = stringResource(R.string.player_lyrics_interlude)
    Row(
        Modifier
            .padding(start = if (duet) 0.dp else dotSize * (litScale - 1) / 2, end = if (duet) dotSize * (litScale - 1) / 2 else 0.dp)
            .semantics { contentDescription = description },
        horizontalArrangement = Arrangement.spacedBy(dotSize * 0.9f),
    ) {
        repeat(LyricsInterlude.DOT_COUNT) { index ->
            val lit = gap.isDotLit(index, milliseconds)
            val progress by animateFloatAsState(
                if (lit) 1f else 0f,
                if (motionEnabled) tween(450, easing = FastOutSlowInEasing) else tween(0),
                label = "lyrics-interlude-dot",
            )
            val base = if (browsing) 1f else idleOpacity
            Box(
                Modifier
                    .size(dotSize)
                    .graphicsLayer {
                        val scale = 1f + (litScale - 1f) * progress
                        scaleX = scale
                        scaleY = scale
                    }
                    .background(color.copy(alpha = base + (1f - base) * progress), CircleShape),
            )
        }
    }
}

/** `Credit: ` followed by provider markdown; only http(s) links stay tappable and images are dropped. */
@Composable
internal fun LyricsCreditText(credit: String, style: TextStyle, color: Color) {
    val prefix = stringResource(R.string.player_lyrics_credit_prefix)
    val text = remember(credit, prefix, color) { lyricsCreditText(prefix, credit, color) } ?: return
    Text(text, style = style, color = color, modifier = Modifier.fillMaxWidth())
}

private val CreditImage = Regex("""(?<!\\)!\[(?:\\.|[^\]\\])*]\((?:\\.|[^()\\]|\([^()]*\))*\)""")
private val CreditLink = Regex("""(?<!\\)\[((?:\\.|[^\]\\])*)]\(([^()\s]*)\)""")
private val CreditEscape = Regex("""\\([\\`*_{}\[\]()#+\-.!])""")

internal fun lyricsCreditText(prefix: String, credit: String, color: Color): AnnotatedString? {
    val markdown = credit.trim().replace(CreditImage, "")
    if (markdown.isBlank()) return null
    return buildAnnotatedString {
        append(prefix)
        var cursor = 0
        for (match in CreditLink.findAll(markdown)) {
            append(markdown.substring(cursor, match.range.first).replace(CreditEscape, "$1"))
            val label = match.groupValues[1].replace(CreditEscape, "$1")
            val url = match.groupValues[2]
            if (url.startsWith("https://", ignoreCase = true) || url.startsWith("http://", ignoreCase = true)) {
                withLink(LinkAnnotation.Url(url, TextLinkStyles(SpanStyle(color = color, textDecoration = TextDecoration.Underline)))) {
                    append(label)
                }
            } else {
                append(label)
            }
            cursor = match.range.last + 1
        }
        append(markdown.substring(cursor).replace(CreditEscape, "$1"))
    }.takeIf { it.text.length > prefix.length && it.text.substring(prefix.length).isNotBlank() }
}
