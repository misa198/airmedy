package me.misa198.airmedy.lyrics

import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** TTML parser shared with the macOS app (`TTMLLyricsParser.swift`). Times are milliseconds. */
object TtmlLyricsParser {
    class ParseException(message: String) : Exception(message)

    fun parse(ttml: String): LyricParseResult {
        if (ttml.isEmpty()) throw ParseException("TTMLParser: Input must be a valid XML string.")
        val root = try {
            LyricsXmlReader.parse(ttml)
        } catch (error: LyricsXmlException) {
            throw ParseException("TTMLParser: XML parsing error: ${error.message}")
        }
        return TtmlConverter.lyrics(TtmlReader.read(root))
    }

    /** `12.5s`, `hh:mm:ss.fff`, `mm:ss.fff` or `ss.fff` in milliseconds; anything else is 0. */
    fun parseTime(value: String?): Int = TtmlReader.parseTime(value)
}

private object NS {
    const val TT = "http://www.w3.org/ns/ttml"
    const val TTM = "http://www.w3.org/ns/ttml#metadata"
    const val ITUNES = "http://music.apple.com/lyric-ttml-internal"
    const val AMLL = "http://www.example.com/ns/amll"
    const val XML = "http://www.w3.org/XML/1998/namespace"
    const val TTS = "http://www.w3.org/ns/ttml#styling"
}

private data class Syllable(
    var text: String,
    val startTime: Int,
    val endTime: Int,
    /** The text never contains the trailing space; this flag adds it. */
    var endsWithSpace: Boolean = false,
    val ruby: List<LyricRuby>? = null,
    val obscene: Boolean = false,
    val emptyBeat: Int? = null,
)

private data class SubContent(val language: String?, val text: String, val words: List<Syllable>? = null)

/** A class so background vocals nest and sidecar entries can be appended later. */
private class Content(
    var text: String,
    val startTime: Int,
    val endTime: Int,
    var words: List<Syllable>?,
    var translations: List<SubContent>?,
    var romanizations: List<SubContent>?,
    var backgroundVocal: Content?,
) {
    var agentID: String? = null
}

private class Agent(val type: String?)

private class Metadata {
    var language: String? = null
    var timingMode: String? = null
    var songwriters = mutableListOf<String>()
    var title = mutableListOf<String>()
    var artist = mutableListOf<String>()
    var album = mutableListOf<String>()
    var isrc = mutableListOf<String>()
    var authorIDs = mutableListOf<String>()
    var authorNames = mutableListOf<String>()
    val agents = mutableMapOf<String, Agent>()

    /** `ncmMusicId`, `qqMusicId`, `spotifyId`, `appleMusicId`. */
    var platformIDs = mutableMapOf<String, MutableList<String>>()
    var rawProperties = mutableListOf<Pair<String, MutableList<String>>>()
}

private class Sidecar {
    val translations = mutableListOf<SubContent>()
    val romanizations = mutableListOf<SubContent>()
    val bgTranslations = mutableListOf<SubContent>()
    val bgRomanizations = mutableListOf<SubContent>()
}

private class NodeState {
    val fullText = StringBuilder()
    val words = mutableListOf<Syllable>()
    val translations = mutableListOf<SubContent>()
    val romanizations = mutableListOf<SubContent>()
    val bgTranslations = mutableListOf<SubContent>()
    val bgRomanizations = mutableListOf<SubContent>()
    var backgroundVocal: Content? = null
}

private typealias Node = LyricsXmlNode

private object TtmlReader {
    private val ClockTime = Regex("^(?:(?:([0-9]+):)?([0-9]+):)?([0-9]+(?:\\.[0-9]+)?)$")

    fun read(root: Node): Pair<Metadata, List<Content>> {
        val sidecar = mutableMapOf<String, Sidecar>()
        val metadata = Metadata()
        elements(root, "head").firstOrNull()?.let { head ->
            parseTtmElements(head, metadata)
            parseAmllMeta(head, metadata)
            parseITunesExtensions(head, metadata, sidecar)
            deduplicate(metadata)
        }

        attribute(root, NS.XML, "lang")?.takeIf(String::isNotEmpty)?.let { metadata.language = it }
        val timing = attribute(root, NS.ITUNES, "timing")
        if (timing == "Word" || timing == "Line") metadata.timingMode = timing
        val lines = elements(root, "body").firstOrNull()?.let { parseBody(it, sidecar) }.orEmpty()
        if (metadata.timingMode == null) {
            val hasWordTiming = lines.any { (it.words?.size ?: 0) > 1 || (it.backgroundVocal?.words?.size ?: 0) > 1 }
            metadata.timingMode = if (hasWordTiming) "Word" else "Line"
        }
        return metadata to lines
    }

    // Head

    private fun parseTtmElements(head: Node, metadata: Metadata) {
        elements(head, NS.TTM, "title").firstOrNull()?.textContent?.takeIf(String::isNotEmpty)?.let {
            metadata.title += LyricsParsingText.trim(it)
        }
        for (agent in elements(head, NS.TTM, "agent")) {
            val id = attribute(agent, NS.XML, "id")?.takeIf(String::isNotEmpty) ?: continue
            val type = attribute(agent, NS.TTM, "type", fallback = "type")
            metadata.agents[id] = Agent(type?.takeIf(String::isNotEmpty))
        }
    }

    private fun parseAmllMeta(head: Node, metadata: Metadata) {
        for (meta in elements(head, NS.AMLL, "meta")) {
            val key = attribute(meta, NS.AMLL, "key")?.takeIf(String::isNotEmpty) ?: continue
            val rawValue = attribute(meta, NS.AMLL, "value")?.takeIf(String::isNotEmpty) ?: continue
            val value = LyricsParsingText.trim(rawValue)
            if (value.isEmpty()) continue
            when (key) {
                "musicName" -> metadata.title += value
                "artists" -> metadata.artist += value
                "album" -> metadata.album += value
                "isrc" -> metadata.isrc += value
                "ttmlAuthorGithub" -> metadata.authorIDs += value
                "ttmlAuthorGithubLogin" -> metadata.authorNames += value
                "ncmMusicId", "qqMusicId", "spotifyId", "appleMusicId" -> metadata.platformIDs.getOrPut(key) { mutableListOf() } += value
                else -> {
                    val existing = metadata.rawProperties.firstOrNull { it.first == key }
                    if (existing != null) existing.second += value else metadata.rawProperties += key to mutableListOf(value)
                }
            }
        }
    }

    private fun parseITunesExtensions(head: Node, metadata: Metadata, sidecar: MutableMap<String, Sidecar>) {
        for (iTunesMetadata in elements(head, "iTunesMetadata")) {
            elements(iTunesMetadata, "songwriters").firstOrNull()?.let { container ->
                for (writer in elements(container, "songwriter")) {
                    val name = LyricsParsingText.trim(writer.textContent)
                    if (name.isNotEmpty()) metadata.songwriters += name
                }
            }
            for ((containerName, itemName, isTranslation) in listOf(
                Triple("translations", "translation", true),
                Triple("transliterations", "transliteration", false),
            )) {
                val container = elements(iTunesMetadata, containerName).firstOrNull() ?: continue
                for (item in elements(container, itemName)) {
                    val language = attribute(item, NS.XML, "lang")
                    for (textElement in elements(item, "text")) {
                        val id = textElement.attributes.firstOrNull { it.name == "for" }?.value?.takeIf(String::isNotEmpty) ?: continue
                        val (main, background) = extractSubContent(parseCommonContent(textElement), language, ignoreWords = false)
                        val entry = sidecar.getOrPut(id, ::Sidecar)
                        if (main != null) (if (isTranslation) entry.translations else entry.romanizations) += main
                        if (background != null) (if (isTranslation) entry.bgTranslations else entry.bgRomanizations) += background
                    }
                }
            }
        }
    }

    private fun deduplicate(metadata: Metadata) {
        fun MutableList<String>.unique() = distinct().toMutableList()
        metadata.title = metadata.title.unique()
        metadata.artist = metadata.artist.unique()
        metadata.album = metadata.album.unique()
        metadata.isrc = metadata.isrc.unique()
        metadata.authorIDs = metadata.authorIDs.unique()
        metadata.authorNames = metadata.authorNames.unique()
        metadata.songwriters = metadata.songwriters.unique()
        metadata.platformIDs = metadata.platformIDs.mapValues { it.value.unique() }.toMutableMap()
        metadata.rawProperties = metadata.rawProperties.map { it.first to it.second.unique() }.toMutableList()
    }

    private fun extractSubContent(base: Content, language: String?, ignoreWords: Boolean): Pair<SubContent?, SubContent?> {
        val lang = language?.takeIf(String::isNotEmpty)
        fun subContent(content: Content): SubContent? {
            val text = LyricsParsingText.collapsingWhitespace(content.text, trim = true)
            val words = if (ignoreWords) null else content.words?.takeIf(List<Syllable>::isNotEmpty)
            if (text.isEmpty() && words == null) return null
            // A lone 0–0 fallback word carries no timing.
            val timed = words?.takeUnless { it.size == 1 && it[0].startTime == 0 && it[0].endTime == 0 }
            return SubContent(lang, text, timed)
        }
        return subContent(base) to base.backgroundVocal?.let(::subContent)
    }

    // Body

    private fun parseBody(body: Node, sidecar: Map<String, Sidecar>): List<Content> {
        val lines = mutableListOf<Content>()
        for (element in body.childElements) {
            when (element.localName) {
                "div" -> {
                    val paragraphs = elements(element, NS.TT, "p").ifEmpty { elements(element, "p") }
                    for (paragraph in paragraphs) processLineElement(paragraph, sidecar)?.let(lines::add)
                }
                "p" -> processLineElement(element, sidecar)?.let(lines::add)
            }
        }
        return lines
    }

    private fun processLineElement(paragraph: Node, sidecar: Map<String, Sidecar>): Content? {
        // `itunes:key` only links Apple's head translations; generic TTML lines carry timing alone.
        val id = attribute(paragraph, NS.ITUNES, "key")?.takeIf(String::isNotEmpty)
        val line = parseCommonContent(paragraph)
        if (id == null && line.endTime <= line.startTime) return null
        attribute(paragraph, NS.TTM, "agent")?.takeIf(String::isNotEmpty)?.let { line.agentID = it }
        val external = id?.let(sidecar::get) ?: return line
        if (external.translations.isNotEmpty()) line.translations = line.translations.orEmpty() + external.translations
        if (external.romanizations.isNotEmpty()) line.romanizations = line.romanizations.orEmpty() + external.romanizations
        line.backgroundVocal?.let { background ->
            if (external.bgTranslations.isNotEmpty()) background.translations = background.translations.orEmpty() + external.bgTranslations
            if (external.bgRomanizations.isNotEmpty()) background.romanizations = background.romanizations.orEmpty() + external.bgRomanizations
        }
        return line
    }

    private fun parseCommonContent(element: Node): Content {
        val begin = attribute(element, NS.XML, "begin", fallback = "begin")
        val end = attribute(element, NS.XML, "end", fallback = "end")
        val originalStart = parseTime(begin)
        val originalEnd = parseTime(end)

        val state = NodeState()
        for (node in element.children) {
            when (node.kind) {
                LyricsXmlNode.Kind.Text -> processTextNode(node, state)
                LyricsXmlNode.Kind.Element -> processElementNode(node, state)
                LyricsXmlNode.Kind.CData -> Unit
            }
        }

        state.backgroundVocal?.let { background ->
            if (state.bgTranslations.isNotEmpty()) background.translations = background.translations.orEmpty() + state.bgTranslations
            if (state.bgRomanizations.isNotEmpty()) background.romanizations = background.romanizations.orEmpty() + state.bgRomanizations
        }

        if (state.words.isNotEmpty()) {
            state.words[0].text = LyricsParsingText.trimStart(state.words[0].text)
            val last = state.words.last()
            last.text = LyricsParsingText.trimEnd(last.text)
            last.endsWithSpace = false
        }

        // Children widen the element's own range; a missing (0) bound takes theirs.
        var startTime = originalStart
        var endTime = originalEnd
        val timed = state.words.map { it.startTime to it.endTime }.toMutableList()
        state.backgroundVocal?.let { timed += it.startTime to it.endTime }
        if (timed.isNotEmpty()) {
            val minChildStart = timed.minOf { it.first }
            val maxChildEnd = max(0, timed.maxOf { it.second })
            if (startTime == 0 || (minChildStart > 0 && minChildStart < startTime)) startTime = minChildStart
            if (endTime == 0 || maxChildEnd > endTime) endTime = maxChildEnd
        }

        val text = LyricsParsingText.collapsingWhitespace(state.fullText.toString(), trim = true)
        if (state.words.isEmpty() && text.isNotEmpty() && (begin != null || end != null)) {
            state.words += Syllable(
                text,
                if (originalStart > 0) originalStart else startTime,
                if (originalEnd > 0) originalEnd else endTime,
            )
        }

        return Content(
            text, startTime, endTime,
            words = state.words.takeIf { it.isNotEmpty() }?.toList(),
            translations = state.translations.takeIf { it.isNotEmpty() }?.toList(),
            romanizations = state.romanizations.takeIf { it.isNotEmpty() }?.toList(),
            backgroundVocal = state.backgroundVocal,
        )
    }

    private fun processTextNode(node: Node, state: NodeState) {
        val raw = node.text
        val isFormatting = '\n' in raw
        if (isFormatting && LyricsParsingText.isBlank(raw)) return
        val normalized = LyricsParsingText.collapsingWhitespace(raw, trim = false)
        state.fullText.append(normalized)
        if (!isFormatting && normalized.isNotEmpty() && LyricsParsingText.isBlank(normalized) && state.words.isNotEmpty()) {
            state.words.last().endsWithSpace = true
        }
    }

    private fun processElementNode(element: Node, state: NodeState) {
        if (attribute(element, NS.TTS, "ruby", fallback = "tts:ruby") == "container") {
            processRubyElement(element, state)
            return
        }
        when (attribute(element, NS.TTM, "role")) {
            "x-bg" -> state.backgroundVocal = parseBackgroundVocal(element)
            "x-translation" -> {
                val (main, background) = parseInlineSubContent(element)
                main?.let(state.translations::add)
                background?.let(state.bgTranslations::add)
            }
            "x-roman" -> {
                val (main, background) = parseInlineSubContent(element)
                main?.let(state.romanizations::add)
                background?.let(state.bgRomanizations::add)
            }
            else -> processWordElement(element, state)
        }
    }

    private fun processRubyElement(container: Node, state: NodeState) {
        val (obscene, emptyBeat) = wordFlags(container)
        var baseText = ""
        val rubyTags = mutableListOf<LyricRuby>()
        for (child in container.childElements) {
            when (attribute(child, NS.TTS, "ruby", fallback = "tts:ruby")) {
                "base" -> baseText = LyricsParsingText.collapsingWhitespace(child.textContent, trim = false)
                "textContainer" -> for (tag in child.childElements) {
                    if (attribute(tag, NS.TTS, "ruby", fallback = "tts:ruby") != "text") continue
                    val begin = attribute(tag, NS.XML, "begin", fallback = "begin")
                    val end = attribute(tag, NS.XML, "end", fallback = "end")
                    val text = LyricsParsingText.collapsingWhitespace(tag.textContent, trim = true)
                    if (text.isNotEmpty() && !begin.isNullOrEmpty() && !end.isNullOrEmpty()) {
                        rubyTags += LyricRuby(parseTime(begin), parseTime(end), text)
                    }
                }
            }
        }
        if (baseText.isEmpty()) return
        state.fullText.append(baseText)

        val text = LyricsParsingText.trim(baseText)
        if (text.isEmpty()) return
        if (LyricsParsingText.isWhitespace(baseText.first()) && state.words.isNotEmpty()) state.words.last().endsWithSpace = true
        state.words += Syllable(
            text = text,
            startTime = rubyTags.minOfOrNull { it.startTime } ?: 0,
            endTime = rubyTags.maxOfOrNull { it.endTime } ?: 0,
            endsWithSpace = LyricsParsingText.isWhitespace(baseText.last()),
            ruby = rubyTags.takeIf { it.isNotEmpty() },
            obscene = obscene,
            emptyBeat = emptyBeat,
        )
    }

    private fun processWordElement(element: Node, state: NodeState) {
        val begin = attribute(element, NS.XML, "begin", fallback = "begin")
        val end = attribute(element, NS.XML, "end", fallback = "end")
        val (obscene, emptyBeat) = wordFlags(element)
        val raw = element.textContent
        val normalized = LyricsParsingText.collapsingWhitespace(raw, trim = false)
        state.fullText.append(normalized)

        if (begin.isNullOrEmpty() || end.isNullOrEmpty()) return
        val isFormatting = '\n' in raw
        val startsWithSpace = !isFormatting && normalized.firstOrNull()?.let(LyricsParsingText::isWhitespace) == true
        val endsWithSpace = !isFormatting && normalized.lastOrNull()?.let(LyricsParsingText::isWhitespace) == true
        if (startsWithSpace && state.words.isNotEmpty()) state.words.last().endsWithSpace = true

        val text = LyricsParsingText.trim(normalized)
        if (text.isEmpty()) return
        state.words += Syllable(text, parseTime(begin), parseTime(end), endsWithSpace, obscene = obscene, emptyBeat = emptyBeat)
    }

    /** Background vocals drop their outer half- or full-width parentheses. */
    private fun parseBackgroundVocal(element: Node): Content {
        val content = parseCommonContent(element)
        content.backgroundVocal = null
        content.text = trimParentheses(content.text, leading = true, trailing = true)
        val words = content.words
        if (!words.isNullOrEmpty()) {
            val first = words[0]
            first.text = LyricsParsingText.trimStart(trimParentheses(first.text, leading = true, trailing = false))
            val last = words.last()
            last.text = LyricsParsingText.trimEnd(trimParentheses(last.text, leading = false, trailing = true))
        }
        return content
    }

    /** Inline translations and romanizations never carry word timing; only the sidecar does. */
    private fun parseInlineSubContent(element: Node): Pair<SubContent?, SubContent?> =
        extractSubContent(parseCommonContent(element), attribute(element, NS.XML, "lang"), ignoreWords = true)

    // Values

    private fun wordFlags(element: Node): Pair<Boolean, Int?> {
        val obscene = attribute(element, NS.AMLL, "obscene", fallback = "amll:obscene") == "true"
        val emptyBeat = attribute(element, NS.AMLL, "empty-beat", fallback = "amll:empty-beat")
            ?.takeIf(String::isNotEmpty)?.let(LyricsParsingText::parseInt)
        return obscene to emptyBeat
    }

    private fun trimParentheses(text: String, leading: Boolean, trailing: Boolean): String {
        var result = text
        if (leading) result = result.trimStart('(', '（')
        if (trailing) result = result.trimEnd(')', '）')
        return result
    }

    fun parseTime(value: String?): Int {
        if (value == null) return 0
        val text = LyricsParsingText.trim(value)
        if (text.isEmpty()) return 0
        if (text.endsWith("s")) {
            val number = LyricsParsingText.trim(text.dropLast(1))
            return milliseconds(if (number.isEmpty()) 0.0 else swiftDouble(number))
        }
        val match = ClockTime.matchEntire(text) ?: return 0
        val seconds = match.groupValues[3].toDoubleOrNull() ?: return 0
        val minutes = match.groups[2]?.value?.toDoubleOrNull() ?: 0.0
        val hours = match.groups[1]?.value?.toDoubleOrNull() ?: 0.0
        return milliseconds(hours * 3600 + minutes * 60 + seconds)
    }

    /** Swift `Double(String)`: decimal or exponent notation only (no Kotlin suffixes such as `f`/`d`). */
    private fun swiftDouble(text: String): Double? =
        if (SwiftDecimal.matches(text)) text.toDoubleOrNull() else null

    private val SwiftDecimal = Regex("^[+-]?(?:[0-9]+(?:\\.[0-9]*)?|\\.[0-9]+)(?:[eE][+-]?[0-9]+)?$")

    /** `Math.round(seconds * 1000)`, with non-finite or absurd values treated as missing. */
    private fun milliseconds(seconds: Double?): Int {
        if (seconds == null) return 0
        val value = floor(seconds * 1000 + 0.5)
        if (!value.isFinite() || abs(value) >= 1e15) return 0
        return value.toLong().coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong()).toInt()
    }

    // DOM helpers (xmldom `getElementsByTagName*` / `getAttr` semantics)

    /** Descendants (and the element itself) whose qualified name is `name`, in document order. */
    private fun elements(element: Node, name: String): List<Node> = elements(element) { it.name == name }

    private fun elements(element: Node, namespace: String, localName: String): List<Node> =
        elements(element) { it.uri == namespace && it.localName == localName }

    private fun elements(element: Node, matches: (Node) -> Boolean): List<Node> {
        val result = mutableListOf<Node>()
        fun visit(node: Node) {
            if (matches(node)) result += node
            for (child in node.childElements) visit(child)
        }
        visit(element)
        return result
    }

    /**
     * Namespaced attribute, then the literal fallback name, then any attribute with that local name
     * (lenient toward prefix and namespace mistakes).
     */
    fun attribute(element: Node, namespace: String, name: String, fallback: String? = null): String? {
        val attributes = element.attributes
        attributes.firstOrNull { it.uri == namespace && it.localName == name }?.value?.takeIf(String::isNotEmpty)?.let { return it }
        if (fallback != null) attributes.firstOrNull { it.name == fallback }?.value?.takeIf(String::isNotEmpty)?.let { return it }
        return attributes.firstOrNull { it.localName == name }?.value
    }
}

private object TtmlConverter {
    fun lyrics(result: Pair<Metadata, List<Content>>): LyricParseResult {
        val (metadata, contents) = result
        val lines = mutableListOf<LyricLine>()
        var lastPersonAgentID: String? = null
        var lastPersonIsDuet = false
        for (line in contents) {
            val agentID = line.agentID ?: "v1"
            val type = metadata.agents[agentID]?.type
            // Apple Music duet sides: a group is never a duet and does not affect alternation; the
            // first person is the main side unless typed `other`; each new person flips sides.
            var isDuet = false
            if (type != "group") {
                when (lastPersonAgentID) {
                    null -> {
                        isDuet = type == "other"
                        lastPersonAgentID = agentID
                        lastPersonIsDuet = isDuet
                    }
                    agentID -> isDuet = lastPersonIsDuet
                    else -> {
                        isDuet = !lastPersonIsDuet
                        lastPersonAgentID = agentID
                        lastPersonIsDuet = isDuet
                    }
                }
            }
            lines += convert(line, isBG = false, isDuet = isDuet)
            line.backgroundVocal?.let { lines += convert(it, isBG = true, isDuet = isDuet) }
        }
        return LyricParseResult(lines, metadata(metadata))
    }

    private fun convert(source: Content, isBG: Boolean, isDuet: Boolean): LyricLine {
        var words = source.words?.map(::word).orEmpty()
        if (words.isEmpty()) words = listOf(LyricWord(source.startTime, source.endTime, source.text))
        val translations = source.translations.orEmpty().map {
            LyricAuxiliaryText(it.language, it.text, it.words.orEmpty().map(::word))
        }
        val romanizations = source.romanizations.orEmpty().map { romanization ->
            val romanWords = romanization.words.orEmpty()
            LyricAuxiliaryText(
                romanization.language, romanization.text, romanWords.map(::word),
                alignedWords = if (romanWords.isEmpty()) emptyList() else align(words, romanWords),
            )
        }
        romanizations.firstOrNull()?.alignedWords?.takeIf(List<String>::isNotEmpty)?.let { aligned ->
            words = words.mapIndexed { index, word -> word.copy(romanWord = aligned[index]) }
        }
        val firstRomanization = source.romanizations?.firstOrNull()
        return LyricLine(
            words = words,
            translatedLyric = translations.firstOrNull()?.text.orEmpty(),
            romanLyric = if (firstRomanization?.words.isNullOrEmpty()) firstRomanization?.text.orEmpty() else "",
            translations = translations,
            romanizations = romanizations,
            isBG = isBG,
            isDuet = isDuet,
            startTime = source.startTime,
            endTime = source.endTime,
        )
    }

    private fun word(syllable: Syllable) = LyricWord(
        startTime = syllable.startTime,
        endTime = syllable.endTime,
        word = syllable.text + if (syllable.endsWithSpace) " " else "",
        obscene = syllable.obscene,
        emptyBeat = syllable.emptyBeat,
        ruby = syllable.ruby.orEmpty(),
    )

    /**
     * Matches each main word to a romanization syllable: an equal start (±2 ms) wins at once, otherwise
     * the best time overlap (IoU ≥ 0.1). Search moves forward only.
     */
    private fun align(words: List<LyricWord>, romanWords: List<Syllable>): List<String> {
        val fastTrackTolerance = 2
        val minimumIoU = 0.1
        val aligned = MutableList(words.size) { "" }
        var searchStart = 0
        for ((index, main) in words.withIndex()) {
            var bestIoU = 0.0
            var bestMatch: Int? = null
            var fastTracked = false
            var candidate = searchStart
            while (candidate < romanWords.size) {
                val sub = romanWords[candidate]
                if (abs(main.startTime - sub.startTime) <= fastTrackTolerance) {
                    aligned[index] = sub.text
                    searchStart = candidate + 1
                    fastTracked = true
                    break
                }
                val intersection = max(0, min(main.endTime, sub.endTime) - max(main.startTime, sub.startTime))
                if (intersection > 0) {
                    val union = max(1, max(main.endTime, sub.endTime) - min(main.startTime, sub.startTime))
                    val iou = intersection.toDouble() / union.toDouble()
                    if (iou > bestIoU) {
                        bestIoU = iou
                        bestMatch = candidate
                    }
                }
                if (sub.startTime >= main.endTime) break
                candidate++
            }
            if (!fastTracked && bestMatch != null && bestIoU >= minimumIoU) {
                aligned[index] = romanWords[bestMatch].text
                searchStart = bestMatch + 1
            }
        }
        return aligned
    }

    private fun metadata(source: Metadata): List<LyricMetadataEntry> {
        // The always-present arrays are emitted even when empty.
        val entries = mutableListOf(
            LyricMetadataEntry("musicName", source.title),
            LyricMetadataEntry("artists", source.artist),
            LyricMetadataEntry("album", source.album),
            LyricMetadataEntry("isrc", source.isrc),
            LyricMetadataEntry("ttmlAuthorGithub", source.authorIDs),
            LyricMetadataEntry("ttmlAuthorGithubLogin", source.authorNames),
        )
        source.language?.let { entries += LyricMetadataEntry("language", listOf(it)) }
        source.timingMode?.let { entries += LyricMetadataEntry("timingMode", listOf(it)) }
        entries += LyricMetadataEntry("songwriters", source.songwriters)
        for (key in listOf("ncmMusicId", "qqMusicId", "spotifyId", "appleMusicId")) {
            source.platformIDs[key]?.let { entries += LyricMetadataEntry(key, it) }
        }
        entries += source.rawProperties.map { LyricMetadataEntry(it.first, it.second) }
        return entries
    }
}
