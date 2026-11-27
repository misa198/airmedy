package me.misa198.airmedy.lyrics

/**
 * Small XML tree used by the TTML parser. Unlike a whitespace-dropping DOM, it keeps every text node
 * because TTML word spacing lives in whitespace-only text between spans.
 */
internal class LyricsXmlNode(val kind: Kind) {
    enum class Kind { Element, Text, CData }

    class Attribute(val name: String, val localName: String, val uri: String?, val value: String)

    var name = ""
    var localName = ""
    var uri: String? = null
    var attributes: List<Attribute> = emptyList()
    val children = mutableListOf<LyricsXmlNode>()
    var text = ""

    /** DOM `textContent`: every descendant text and CDATA section. */
    val textContent: String
        get() = if (kind == Kind.Element) children.joinToString("") { it.textContent } else text

    val childElements: List<LyricsXmlNode> get() = children.filter { it.kind == Kind.Element }
}

/** Formats TTML for the source editor while leaving the selected lyric unchanged. */
fun formatLyricsSource(lyric: Lyric): String {
    val content = lyric.content
    val isTtml = lyric.format == LyricsFormat.TTML || (lyric.format == null && PrepareLyrics.hasTtmlRoot(content))
    if (!isTtml || content.encodeToByteArray().size > PrepareLyrics.MAX_LYRIC_BYTES) return content
    return try {
        LyricsXmlReader.indentTtml(content)
    } catch (_: LyricsXmlException) {
        content
    }
}

internal class LyricsXmlException(message: String) : Exception(message)

/**
 * Non-validating XML 1.0 reader without DTD support. A document type declaration is rejected, so no
 * entity is ever expanded beyond the five predefined ones and character references.
 */
internal object LyricsXmlReader {
    private const val XmlNamespace = "http://www.w3.org/XML/1998/namespace"
    private const val MaxDepth = 256

    fun parse(source: String): LyricsXmlNode = Reader(normalize(source)).document()

    fun indentTtml(source: String): String {
        val text = normalize(source)
        val indentation = TtmlIndentation(text)
        Reader(text, indentation).document()
        return indentation.finish()
    }

    private fun normalize(source: String): String =
        source.removePrefix("\uFEFF").replace("\r\n", "\n").replace('\r', '\n')

    private class Reader(private val text: String, private val indentation: TtmlIndentation? = null) {
        private var index = 0
        private val stack = mutableListOf<LyricsXmlNode>()
        private val scopes = mutableListOf(mapOf("xml" to XmlNamespace))
        private var root: LyricsXmlNode? = null

        fun document(): LyricsXmlNode {
            while (index < text.length) {
                val start = index
                val depth = stack.size
                when {
                    text.startsWith("<?", index) -> skipPast("?>")
                    text.startsWith("<!--", index) -> comment()
                    text.startsWith("<![CDATA[", index) -> cdata()
                    text.startsWith("<!", index) -> fail("unsupported declaration")
                    text.startsWith("</", index) -> endTag()
                    text[index] == '<' -> startTag()
                    else -> characters()
                }
                if (indentation != null && text[start] == '<') {
                    val opened = if (stack.size > depth) stack.last() else null
                    indentation.appendMarkup(start, index, minOf(depth, stack.size), opened, closed = stack.size < depth)
                }
            }
            if (stack.isNotEmpty()) fail("unclosed element <${stack.last().name}>")
            return root ?: fail("no root element")
        }

        private fun fail(reason: String): Nothing = throw LyricsXmlException(reason)

        private fun skipPast(marker: String) {
            val end = text.indexOf(marker, index)
            if (end < 0) fail("unterminated markup")
            index = end + marker.length
        }

        private fun comment() {
            val end = text.indexOf("-->", index + 4)
            if (end < 0) fail("unterminated comment")
            index = end + 3
        }

        private fun cdata() {
            if (stack.isEmpty()) fail("CDATA outside the root element")
            val start = index + 9
            val end = text.indexOf("]]>", start)
            if (end < 0) fail("unterminated CDATA section")
            append(text.substring(start, end), LyricsXmlNode.Kind.CData)
            index = end + 3
        }

        private fun characters() {
            val end = text.indexOf('<', index).let { if (it < 0) text.length else it }
            val raw = text.substring(index, end)
            index = end
            if (stack.isEmpty()) {
                if (!raw.all { it == ' ' || it == '\t' || it == '\n' }) fail("text outside the root element")
                return
            }
            append(decode(raw, attribute = false), LyricsXmlNode.Kind.Text)
        }

        /** Adjacent character data forms one text node. */
        private fun append(value: String, kind: LyricsXmlNode.Kind) {
            val parent = stack.lastOrNull() ?: return
            val last = parent.children.lastOrNull()
            if (last != null && last.kind == kind) {
                last.text += value
            } else {
                parent.children += LyricsXmlNode(kind).also { it.text = value }
            }
        }

        private fun startTag() {
            if (stack.isEmpty() && root != null) fail("multiple root elements")
            if (stack.size >= MaxDepth) fail("elements nested too deeply")
            index++
            val elementName = name()
            val rawAttributes = mutableListOf<Pair<String, String>>()
            while (true) {
                val hadSpace = skipSpace()
                if (index >= text.length) fail("unterminated start tag")
                if (text.startsWith("/>", index) || text[index] == '>') break
                if (!hadSpace) fail("missing space before attribute")
                val attributeName = name()
                skipSpace()
                if (index >= text.length || text[index] != '=') fail("missing attribute value")
                index++
                skipSpace()
                val quote = text.getOrNull(index)
                if (quote != '"' && quote != '\'') fail("unquoted attribute value")
                val end = text.indexOf(quote, index + 1)
                if (end < 0) fail("unterminated attribute value")
                val raw = text.substring(index + 1, end)
                if ('<' in raw) fail("'<' in attribute value")
                if (rawAttributes.any { it.first == attributeName }) fail("duplicate attribute $attributeName")
                rawAttributes += attributeName to decode(raw, attribute = true)
                index = end + 1
            }
            val selfClosing = text.startsWith("/>", index)
            index += if (selfClosing) 2 else 1

            val scope = scopes.last().toMutableMap()
            val plain = mutableListOf<Pair<String, String>>()
            for ((attributeName, value) in rawAttributes.sortedBy { it.first }) {
                when {
                    attributeName == "xmlns" -> scope[""] = value
                    attributeName.startsWith("xmlns:") -> scope[attributeName.substring(6)] = value
                    else -> plain += attributeName to value
                }
            }
            val (prefix, local) = split(elementName)
            val element = LyricsXmlNode(LyricsXmlNode.Kind.Element).apply {
                name = elementName
                localName = local
                uri = scope[prefix ?: ""]
                attributes = plain.map { (attributeName, value) ->
                    val (attributePrefix, attributeLocal) = split(attributeName)
                    LyricsXmlNode.Attribute(attributeName, attributeLocal, attributePrefix?.let { scope[it] }, value)
                }
            }
            val parent = stack.lastOrNull()
            if (parent != null) parent.children += element else root = element
            if (!selfClosing) {
                stack += element
                scopes += scope
            }
        }

        private fun endTag() {
            index += 2
            val elementName = name()
            skipSpace()
            if (text.getOrNull(index) != '>') fail("malformed end tag")
            index++
            val open = stack.removeLastOrNull() ?: fail("unexpected end tag </$elementName>")
            if (open.name != elementName) fail("mismatched end tag </$elementName>")
            scopes.removeAt(scopes.lastIndex)
        }

        private fun name(): String {
            val start = index
            while (index < text.length && isNameChar(text[index], index == start)) index++
            if (index == start) fail("missing name")
            return text.substring(start, index)
        }

        private fun skipSpace(): Boolean {
            val start = index
            while (index < text.length && (text[index] == ' ' || text[index] == '\t' || text[index] == '\n')) index++
            return index > start
        }

        private fun isNameChar(c: Char, first: Boolean): Boolean = when {
            c.isLetter() || c == '_' || c == ':' -> true
            first -> c.code >= 0x80 && !c.isWhitespace()
            else -> c.isDigit() || c == '-' || c == '.' || c == '·' || (c.code >= 0x80 && !c.isWhitespace())
        }

        private fun decode(raw: String, attribute: Boolean): String {
            if ('&' !in raw && !(attribute && ('\t' in raw || '\n' in raw))) return raw
            val out = StringBuilder(raw.length)
            var cursor = 0
            while (cursor < raw.length) {
                val c = raw[cursor]
                if (c == '&') {
                    val end = raw.indexOf(';', cursor)
                    if (end < 0) fail("unterminated entity reference")
                    out.append(entity(raw.substring(cursor + 1, end)))
                    cursor = end + 1
                } else {
                    // Attribute-value normalization turns literal tabs and newlines into spaces.
                    out.append(if (attribute && (c == '\t' || c == '\n')) ' ' else c)
                    cursor++
                }
            }
            return out.toString()
        }

        private fun entity(name: String): String = when (name) {
            "lt" -> "<"
            "gt" -> ">"
            "amp" -> "&"
            "quot" -> "\""
            "apos" -> "'"
            else -> {
                val code = when {
                    name.startsWith("#x") -> name.substring(2).takeIf { it.isNotEmpty() }?.toIntOrNull(16)
                    name.startsWith("#") -> name.substring(1).takeIf { it.isNotEmpty() && it.all(Char::isDigit) }?.toIntOrNull()
                    else -> fail("undefined entity &$name;")
                }
                if (code == null || code == 0 || code in 0xD800..0xDFFF || code > 0x10FFFF) fail("invalid character reference")
                codePointString(code)
            }
        }

        private fun codePointString(code: Int): String = if (code < 0x10000) {
            code.toChar().toString()
        } else {
            val value = code - 0x10000
            charArrayOf((0xD800 + (value shr 10)).toChar(), (0xDC00 + (value and 0x3FF)).toChar()).concatToString()
        }

        private fun split(name: String): Pair<String?, String> {
            val colon = name.indexOf(':')
            return if (colon < 0) null to name else name.substring(0, colon) to name.substring(colon + 1)
        }
    }

    private val blockElements = setOf(
        "tt", "head", "body", "div", "styling", "layout", "metadata", "iTunesMetadata",
        "translations", "translation", "transliterations", "transliteration",
    )

    private class TtmlIndentation(private val source: String) {
        private val output = StringBuilder(source.length)
        private var cursor = 0
        private var inlineDepth: Int? = null

        fun appendMarkup(start: Int, end: Int, depth: Int, opened: LyricsXmlNode?, closed: Boolean) {
            if (inlineDepth != null) {
                if (closed && depth == inlineDepth) {
                    output.append(source, cursor, end)
                    cursor = end
                    inlineDepth = null
                }
            } else {
                if ((cursor until start).all { source[it] in " \t\n" }) {
                    if (output.isNotEmpty()) output.append('\n')
                    repeat(depth) { output.append("  ") }
                } else {
                    output.append(source, cursor, start)
                }
                output.append(source, start, end)
                cursor = end

                // Keep mixed content and the spacing between timed spans intact.
                if (opened != null && (opened.localName !in blockElements ||
                        opened.attributes.any { it.uri == XmlNamespace && it.localName == "space" && it.value == "preserve" })
                ) {
                    inlineDepth = depth
                }
            }
            if (output.length > PrepareLyrics.MAX_LYRIC_BYTES) throw LyricsXmlException("formatted lyrics too large")
        }

        fun finish(): String {
            if (output.length + source.length - cursor > PrepareLyrics.MAX_LYRIC_BYTES) {
                throw LyricsXmlException("formatted lyrics too large")
            }
            return output.append(source, cursor, source.length).toString()
        }
    }
}
