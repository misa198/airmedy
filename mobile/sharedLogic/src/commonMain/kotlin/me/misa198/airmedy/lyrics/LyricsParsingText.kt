package me.misa198.airmedy.lyrics

/** JavaScript string semantics the lyrics parsers depend on (`\s`, `trim()`, `parseInt`). */
internal object LyricsParsingText {
    /** ECMAScript WhiteSpace and LineTerminator code points (`\s` and `String.prototype.trim`). */
    fun isWhitespace(c: Char): Boolean = when (c.code) {
        in 0x09..0x0D, 0x20, 0xA0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF -> true
        else -> false
    }

    fun trim(text: CharSequence): String = trimEnd(trimStart(text))

    fun trimStart(text: CharSequence): String {
        var start = 0
        while (start < text.length && isWhitespace(text[start])) start++
        return text.substring(start)
    }

    fun trimEnd(text: CharSequence): String {
        var end = text.length
        while (end > 0 && isWhitespace(text[end - 1])) end--
        return text.substring(0, end)
    }

    fun isBlank(text: CharSequence): Boolean = text.all(::isWhitespace)

    /** `text.replace(/\s+/g, " ")`, optionally trimmed. */
    fun collapsingWhitespace(text: String, trim: Boolean): String {
        val out = StringBuilder(text.length)
        var inRun = false
        for (c in text) {
            if (isWhitespace(c)) {
                if (!inRun) out.append(' ')
                inRun = true
            } else {
                out.append(c)
                inRun = false
            }
        }
        return if (trim) trim(out) else out.toString()
    }

    /** `parseInt(text, 10)`: leading whitespace, optional sign, then the leading decimal digits. */
    fun parseInt(text: String): Int? {
        var rest = trimStart(text)
        var sign = 1
        if (rest.startsWith("-") || rest.startsWith("+")) {
            if (rest[0] == '-') sign = -1
            rest = rest.substring(1)
        }
        val digits = rest.takeWhile { it in '0'..'9' }
        return digits.takeIf(String::isNotEmpty)?.toIntOrNull()?.let { sign * it }
    }
}
