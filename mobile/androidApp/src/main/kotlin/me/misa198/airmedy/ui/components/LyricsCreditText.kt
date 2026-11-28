package me.misa198.airmedy.ui.components

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import me.misa198.airmedy.R

/** `Credit: ` followed by provider markdown; only http(s) links stay tappable and images are dropped. */
@Composable
internal fun LyricsCreditText(credit: String, style: TextStyle, color: Color, modifier: Modifier = Modifier) {
    val prefix = stringResource(R.string.player_lyrics_credit_prefix)
    val text = remember(credit, prefix, color) { lyricsCreditText(prefix, credit, color) } ?: return
    Text(text, style = style, color = color, modifier = modifier.fillMaxWidth())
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
