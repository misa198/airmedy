package me.misa198.airmedy.lyrics

/**
 * Converts desktop TTML lyrics (Apple-style `<p begin end>` lines with optional
 * word `<span begin end>` timing) into the enhanced LRC understood by the Android
 * player: `[line start]word<word end>word<word end>`. Head metadata such as
 * translations is ignored, and background-vocal spans (`ttm:role="x-bg"`) are
 * skipped because their timing overlaps the main vocal.
 */
object TtmlLyrics {
    private val Root = Regex("^\\uFEFF?\\s*(?:(?:<\\?[\\s\\S]*?\\?>|<!--[\\s\\S]*?-->)\\s*)*<(?:[\\w.-]+:)?tt(?=[\\s/>])")
    private val Token = Regex("<!--[\\s\\S]*?-->|<(/?)([\\w.:-]+)((?:\\s+[^>]*?)?)\\s*(/?)>|([^<]+)")
    private val Attribute = Regex("([\\w.:-]+)\\s*=\\s*(\"([^\"]*)\"|'([^']*)')")
    private val Clock = Regex("^(?:(\\d+):)?(?:(\\d+):)?(\\d+(?:\\.\\d+)?)$")
    private val Offset = Regex("^(\\d+(?:\\.\\d+)?)(h|m|s|ms)$")

    fun isTtml(content: String): Boolean = Root.containsMatchIn(content)

    /** Returns null when the document has no lyric lines. */
    fun toEnhancedLrc(content: String): String? {
        val bodyStart = Regex("<(?:[\\w.-]+:)?body\\b").find(content)?.range?.first ?: return null
        val lines = mutableListOf<Line>()
        var line: Line? = null
        var skipDepth = 0
        val spans = ArrayDeque<Span?>()
        for (match in Token.findAll(content, bodyStart)) {
            val text = match.groups[5]?.value
            if (text != null) {
                if (skipDepth == 0) line?.append(decode(text))
                continue
            }
            val closing = match.groupValues[1] == "/"
            val name = match.groupValues[2].substringAfter(':')
            val selfClosing = match.groupValues[4] == "/"
            if (match.value.startsWith("<!--")) continue
            when {
                name == "p" && !closing -> {
                    val attributes = attributes(match.groupValues[3])
                    line = Line(time(attributes["begin"]), time(attributes["end"]))
                    if (selfClosing) { lines += line; line = null }
                }
                name == "p" && closing -> { line?.let(lines::add); line = null }
                name == "br" -> if (skipDepth == 0) line?.append(" ")
                name == "span" && !closing && !selfClosing -> {
                    val attributes = attributes(match.groupValues[3])
                    val background = attributes["role"] == "x-bg"
                    if (background || skipDepth > 0) skipDepth++
                    val begin = time(attributes["begin"])
                    val span = if (skipDepth == 0 && begin != null) Span(begin, time(attributes["end"])) else null
                    spans.addLast(span)
                    if (span != null) line?.startWord(span.begin)
                }
                name == "span" && closing -> {
                    val span = spans.removeLastOrNull()
                    if (skipDepth > 0) skipDepth-- else if (span != null) line?.endWord(span.end)
                }
            }
        }
        val rendered = lines.mapNotNull(Line::render)
        return rendered.takeIf { it.isNotEmpty() }?.joinToString("\n")
    }

    private class Span(val begin: Double, val end: Double?)

    private class Line(val begin: Double?, val end: Double?) {
        private val output = StringBuilder()
        private val plain = StringBuilder()
        private var cursor = begin ?: 0.0
        private var timed = false

        fun append(text: String) {
            output.append(text.replace('\n', ' '))
            plain.append(text.replace('\n', ' '))
        }

        fun startWord(at: Double) {
            // A gap before the word advances the clock with an empty segment.
            if (at > cursor) {
                output.append(marker(at))
                cursor = at
            }
            timed = true
        }

        fun endWord(at: Double?) {
            val end = maxOf(at ?: cursor, cursor)
            output.append(marker(end))
            cursor = end
        }

        fun render(): String? {
            val text = plain.toString().replace(Regex("\\s+"), " ").trim()
            if (text.isEmpty()) return null
            val start = begin ?: return text
            return "[${format(start)}]" + if (timed) output.toString().trim() else text
        }

        private fun marker(seconds: Double) = "<${format(seconds)}>"
    }

    private fun attributes(text: String): Map<String, String> = Attribute.findAll(text).associate { match ->
        match.groupValues[1].substringAfter(':') to decode(match.groups[3]?.value ?: match.groups[4]?.value.orEmpty())
    }

    /** TTML clock (`h:m:s.f`, `m:s.f`, `s.f`) or offset (`1.5s`, `200ms`, `2m`) time in seconds. */
    internal fun time(value: String?): Double? {
        val text = value?.trim()?.takeIf(String::isNotEmpty) ?: return null
        Offset.matchEntire(text)?.let { match ->
            val amount = match.groupValues[1].toDouble()
            return when (match.groupValues[2]) {
                "h" -> amount * 3600
                "m" -> amount * 60
                "ms" -> amount / 1000
                else -> amount
            }
        }
        val match = Clock.matchEntire(text) ?: return null
        val first = match.groups[1]?.value?.toDouble()
        val second = match.groups[2]?.value?.toDouble()
        val seconds = match.groupValues[3].toDouble()
        return when {
            first != null && second != null -> first * 3600 + second * 60 + seconds
            first != null -> first * 60 + seconds
            else -> seconds
        }
    }

    internal fun format(seconds: Double): String {
        val millis = (seconds * 1000).toLong().coerceAtLeast(0)
        val minutes = millis / 60_000
        val remainder = millis % 60_000
        return "${minutes.toString().padStart(2, '0')}:${(remainder / 1000).toString().padStart(2, '0')}." +
            (remainder % 1000).toString().padStart(3, '0')
    }

    private fun decode(text: String): String = Regex("&(#x[0-9a-fA-F]+|#\\d+|amp|lt|gt|quot|apos);").replace(text) { match ->
        when (val entity = match.groupValues[1]) {
            "amp" -> "&"
            "lt" -> "<"
            "gt" -> ">"
            "quot" -> "\""
            "apos" -> "'"
            else -> {
                val code = if (entity.startsWith("#x")) entity.drop(2).toIntOrNull(16) else entity.drop(1).toIntOrNull()
                code?.takeIf { it in 0..0x10FFFF }?.let { codePoint ->
                    if (codePoint <= 0xFFFF) codePoint.toChar().toString()
                    else {
                        val offset = codePoint - 0x10000
                        charArrayOf((0xD800 + (offset shr 10)).toChar(), (0xDC00 + (offset and 0x3FF)).toChar()).concatToString()
                    }
                } ?: match.value
            }
        }
    }
}
