import Foundation

nonisolated enum TTMLLyricsParser {
    struct ParseError: Error, Equatable, CustomStringConvertible {
        let description: String
    }

    static func parse(_ ttml: String) throws -> LyricParseResult {
        guard !ttml.isEmpty else { throw ParseError(description: "TTMLParser: Input must be a valid XML string.") }
        return TTMLConverter.lyrics(TTMLReader().read(try XMLTreeBuilder.build(ttml)))
    }
}

// MARK: - Minimal DOM

/// `XMLDocument` drops whitespace-only text nodes, but word spacing in TTML lives in them, so the
/// parser builds this small tree from `XMLParser` events instead (as xmldom keeps every node).
private nonisolated final class XMLNodeTree {
    enum Kind { case element, text, cdata }

    struct Attribute {
        var name: String
        var localName: String
        var uri: String?
        var value: String
    }

    let kind: Kind
    var name = ""
    var localName = ""
    var uri: String?
    var attributes: [Attribute] = []
    var children: [XMLNodeTree] = []
    var text = ""

    init(kind: Kind) { self.kind = kind }

    /// DOM `textContent`: every descendant text and CDATA section.
    var textContent: String {
        kind == .element ? children.map(\.textContent).joined() : text
    }

    var childElements: [XMLNodeTree] { children.filter { $0.kind == .element } }
}

private nonisolated final class XMLTreeBuilder: NSObject, XMLParserDelegate {
    private static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"
    private var stack: [XMLNodeTree] = []
    private var scopes: [[String: String]] = [["xml": xmlNamespace]]
    private var root: XMLNodeTree?

    static func build(_ text: String) throws -> XMLNodeTree {
        let builder = XMLTreeBuilder()
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse(), parser.parserError == nil, let root = builder.root else {
            let reason = parser.parserError?.localizedDescription ?? "no root element"
            throw TTMLLyricsParser.ParseError(description: "TTMLParser: XML parsing error: \(reason)")
        }
        return root
    }

    private static func split(_ name: String) -> (prefix: String?, local: String) {
        guard let colon = name.firstIndex(of: ":") else { return (nil, name) }
        return (String(name[..<colon]), String(name[name.index(after: colon)...]))
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        // Tree traversal and destruction are recursive, so bound nesting before adding nodes.
        guard stack.count < 256, !Task.isCancelled else {
            parser.abortParsing()
            return
        }
        var scope = scopes[scopes.count - 1]
        var plain: [(String, String)] = []
        // Dictionary order is unspecified; sort so lookups are deterministic.
        for (name, value) in attributes.sorted(by: { $0.key < $1.key }) {
            if name == "xmlns" {
                scope[""] = value
            } else if name.hasPrefix("xmlns:") {
                scope[String(name.dropFirst(6))] = value
            } else {
                plain.append((name, value))
            }
        }
        scopes.append(scope)

        let element = XMLNodeTree(kind: .element)
        let (prefix, local) = Self.split(elementName)
        element.name = elementName
        element.localName = local
        element.uri = scope[prefix ?? ""]
        element.attributes = plain.map { name, value in
            let (prefix, local) = Self.split(name)
            return .init(name: name, localName: local, uri: prefix.flatMap { scope[$0] }, value: value)
        }
        if let parent = stack.last { parent.children.append(element) } else if root == nil { root = element }
        stack.append(element)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName: String?) {
        if !stack.isEmpty {
            stack.removeLast()
            scopes.removeLast()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        append(string, kind: .text)
    }

    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) {
        append(whitespaceString, kind: .text)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        append(String(decoding: CDATABlock, as: UTF8.self), kind: .cdata)
    }

    /// Adjacent character callbacks form one DOM text node.
    private func append(_ text: String, kind: XMLNodeTree.Kind) {
        guard let parent = stack.last else { return }
        if let last = parent.children.last, last.kind == kind {
            last.text += text
        } else {
            let node = XMLNodeTree(kind: kind)
            node.text = text
            parent.children.append(node)
        }
    }
}

// MARK: - Source parser model (`TTMLResult`)

private nonisolated enum NS {
    static let tt = "http://www.w3.org/ns/ttml"
    static let ttm = "http://www.w3.org/ns/ttml#metadata"
    static let itunes = "http://music.apple.com/lyric-ttml-internal"
    static let amll = "http://www.example.com/ns/amll"
    static let xml = "http://www.w3.org/XML/1998/namespace"
    static let tts = "http://www.w3.org/ns/ttml#styling"
}

private nonisolated struct Syllable {
    var text: String
    var startTime: Int
    var endTime: Int
    /// The text never contains the trailing space; this flag adds it.
    var endsWithSpace = false
    var ruby: [LyricRuby]?
    var obscene = false
    var emptyBeat: Int?
}

private nonisolated struct SubContent {
    var language: String?
    var text: String
    var words: [Syllable]?
}

/// `LyricBase`; a class so background vocals nest and sidecar entries can be appended later.
private nonisolated final class Content {
    var text: String
    var startTime: Int
    var endTime: Int
    var words: [Syllable]?
    var translations: [SubContent]?
    var romanizations: [SubContent]?
    var backgroundVocal: Content?
    var agentID: String?

    init(text: String, startTime: Int, endTime: Int, words: [Syllable]?, translations: [SubContent]?,
         romanizations: [SubContent]?, backgroundVocal: Content?) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.words = words
        self.translations = translations
        self.romanizations = romanizations
        self.backgroundVocal = backgroundVocal
    }
}

private nonisolated struct Agent {
    var type: String?
}

private nonisolated struct Metadata {
    var language: String?
    var timingMode: String?
    var songwriters: [String] = []
    var title: [String] = []
    var artist: [String] = []
    var album: [String] = []
    var isrc: [String] = []
    var authorIDs: [String] = []
    var authorNames: [String] = []
    var agents: [String: Agent] = [:]
    /// `ncmMusicId`, `qqMusicId`, `spotifyId`, `appleMusicId`.
    var platformIDs: [String: [String]] = [:]
    var rawProperties: [(key: String, values: [String])] = []
}

private nonisolated struct Sidecar {
    var translations: [SubContent] = []
    var romanizations: [SubContent] = []
    var bgTranslations: [SubContent] = []
    var bgRomanizations: [SubContent] = []
}

private nonisolated struct NodeState {
    var fullText = ""
    var words: [Syllable] = []
    var translations: [SubContent] = []
    var romanizations: [SubContent] = []
    var bgTranslations: [SubContent] = []
    var bgRomanizations: [SubContent] = []
    var backgroundVocal: Content?
}

// MARK: - Reader (`TTMLParser`)

private nonisolated struct TTMLReader {
    private static let clockTime = try! NSRegularExpression(
        pattern: #"^(?:(?:([0-9]+):)?([0-9]+):)?([0-9]+(?:\.[0-9]+)?)$"#)

    func read(_ root: XMLNodeTree) -> (metadata: Metadata, lines: [Content]) {
        var sidecar: [String: Sidecar] = [:]
        var metadata = Metadata()
        if let head = Self.elements(in: root, named: "head").first {
            parseTTMElements(head, into: &metadata)
            parseAMLLMeta(head, into: &metadata)
            parseITunesExtensions(head, into: &metadata, sidecar: &sidecar)
            Self.deduplicate(&metadata)
        }

        if let language = Self.attribute(root, NS.xml, "lang"), !language.isEmpty {
            metadata.language = language
        }
        let timing = Self.attribute(root, NS.itunes, "timing")
        if timing == "Word" || timing == "Line" { metadata.timingMode = timing }
        let lines = Self.elements(in: root, named: "body").first.map { parseBody($0, sidecar: sidecar) } ?? []
        if metadata.timingMode == nil {
            let hasWordTiming = lines.contains {
                ($0.words?.count ?? 0) > 1 || ($0.backgroundVocal?.words?.count ?? 0) > 1
            }
            metadata.timingMode = hasWordTiming ? "Word" : "Line"
        }
        return (metadata, lines)
    }

    // MARK: Head

    private func parseTTMElements(_ head: XMLNodeTree, into metadata: inout Metadata) {
        if let title = Self.elements(in: head, namespace: NS.ttm, localName: "title").first?.textContent,
           !title.isEmpty {
            metadata.title.append(LyricsParsingText.trim(title))
        }
        for agent in Self.elements(in: head, namespace: NS.ttm, localName: "agent") {
            guard let id = Self.attribute(agent, NS.xml, "id"), !id.isEmpty else { continue }
            let type = Self.attribute(agent, NS.ttm, "type", fallback: "type")
            metadata.agents[id] = Agent(type: type?.isEmpty == false ? type : nil)
        }
    }

    private func parseAMLLMeta(_ head: XMLNodeTree, into metadata: inout Metadata) {
        for meta in Self.elements(in: head, namespace: NS.amll, localName: "meta") {
            guard let key = Self.attribute(meta, NS.amll, "key"), !key.isEmpty,
                  let rawValue = Self.attribute(meta, NS.amll, "value"), !rawValue.isEmpty else { continue }
            let value = LyricsParsingText.trim(rawValue)
            guard !value.isEmpty else { continue }
            switch key {
            case "musicName": metadata.title.append(value)
            case "artists": metadata.artist.append(value)
            case "album": metadata.album.append(value)
            case "isrc": metadata.isrc.append(value)
            case "ttmlAuthorGithub": metadata.authorIDs.append(value)
            case "ttmlAuthorGithubLogin": metadata.authorNames.append(value)
            case "ncmMusicId", "qqMusicId", "spotifyId", "appleMusicId":
                metadata.platformIDs[key, default: []].append(value)
            default:
                if let index = metadata.rawProperties.firstIndex(where: { $0.key == key }) {
                    metadata.rawProperties[index].values.append(value)
                } else {
                    metadata.rawProperties.append((key, [value]))
                }
            }
        }
    }

    private func parseITunesExtensions(_ head: XMLNodeTree, into metadata: inout Metadata,
                                       sidecar: inout [String: Sidecar]) {
        for iTunesMetadata in Self.elements(in: head, named: "iTunesMetadata") {
            if let container = Self.elements(in: iTunesMetadata, named: "songwriters").first {
                for writer in Self.elements(in: container, named: "songwriter") {
                    let name = LyricsParsingText.trim(writer.textContent)
                    if !name.isEmpty { metadata.songwriters.append(name) }
                }
            }
            for (containerName, itemName, isTranslation) in [("translations", "translation", true),
                                                             ("transliterations", "transliteration", false)] {
                guard let container = Self.elements(in: iTunesMetadata, named: containerName).first else { continue }
                for item in Self.elements(in: container, named: itemName) {
                    let language = Self.attribute(item, NS.xml, "lang")
                    for textElement in Self.elements(in: item, named: "text") {
                        guard let id = textElement.attributes.first(where: { $0.name == "for" })?.value, !id.isEmpty else {
                            continue
                        }
                        let content = extractSubContent(parseCommonContent(textElement), language: language,
                                                        ignoreWords: false)
                        if let main = content.main {
                            if isTranslation {
                                sidecar[id, default: Sidecar()].translations.append(main)
                            } else {
                                sidecar[id, default: Sidecar()].romanizations.append(main)
                            }
                        }
                        if let background = content.background {
                            if isTranslation {
                                sidecar[id, default: Sidecar()].bgTranslations.append(background)
                            } else {
                                sidecar[id, default: Sidecar()].bgRomanizations.append(background)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func deduplicate(_ metadata: inout Metadata) {
        func unique(_ values: [String]) -> [String] {
            var seen = Set<String>()
            return values.filter { seen.insert($0).inserted }
        }
        metadata.title = unique(metadata.title)
        metadata.artist = unique(metadata.artist)
        metadata.album = unique(metadata.album)
        metadata.isrc = unique(metadata.isrc)
        metadata.authorIDs = unique(metadata.authorIDs)
        metadata.authorNames = unique(metadata.authorNames)
        metadata.songwriters = unique(metadata.songwriters)
        metadata.platformIDs = metadata.platformIDs.mapValues(unique)
        metadata.rawProperties = metadata.rawProperties.map { (key: $0.key, values: unique($0.values)) }
    }

    private func extractSubContent(_ base: Content, language: String?,
                                   ignoreWords: Bool) -> (main: SubContent?, background: SubContent?) {
        let language = language?.isEmpty == false ? language : nil
        func subContent(_ content: Content) -> SubContent? {
            let text = LyricsParsingText.collapsingWhitespace(content.text, trim: true)
            let words = ignoreWords ? nil : content.words.flatMap { $0.isEmpty ? nil : $0 }
            guard !text.isEmpty || words != nil else { return nil }
            var result = SubContent(language: language, text: text)
            // A lone 0–0 fallback word carries no timing.
            if let words, !(words.count == 1 && words[0].startTime == 0 && words[0].endTime == 0) {
                result.words = words
            }
            return result
        }
        return (subContent(base), base.backgroundVocal.flatMap(subContent))
    }

    // MARK: Body

    private func parseBody(_ body: XMLNodeTree, sidecar: [String: Sidecar]) -> [Content] {
        var lines: [Content] = []
        for element in Self.childElements(body) {
            switch element.localName {
            case "div":
                var paragraphs = Self.elements(in: element, namespace: NS.tt, localName: "p")
                if paragraphs.isEmpty { paragraphs = Self.elements(in: element, named: "p") }
                for paragraph in paragraphs {
                    if let line = processLineElement(paragraph, sidecar: sidecar) { lines.append(line) }
                }
            case "p":
                if let line = processLineElement(element, sidecar: sidecar) { lines.append(line) }
            default:
                break
            }
        }
        return lines
    }

    private func processLineElement(_ paragraph: XMLNodeTree, sidecar: [String: Sidecar]) -> Content? {
        // `itunes:key` only links Apple's head translations; generic TTML lines carry timing alone.
        let id = Self.attribute(paragraph, NS.itunes, "key").flatMap { $0.isEmpty ? nil : $0 }
        let line = parseCommonContent(paragraph)
        if id == nil, line.endTime <= line.startTime { return nil }
        if let agentID = Self.attribute(paragraph, NS.ttm, "agent"), !agentID.isEmpty { line.agentID = agentID }
        if let id, let external = sidecar[id] {
            if !external.translations.isEmpty { line.translations = (line.translations ?? []) + external.translations }
            if !external.romanizations.isEmpty {
                line.romanizations = (line.romanizations ?? []) + external.romanizations
            }
            if let background = line.backgroundVocal {
                if !external.bgTranslations.isEmpty {
                    background.translations = (background.translations ?? []) + external.bgTranslations
                }
                if !external.bgRomanizations.isEmpty {
                    background.romanizations = (background.romanizations ?? []) + external.bgRomanizations
                }
            }
        }
        return line
    }

    private func parseCommonContent(_ element: XMLNodeTree) -> Content {
        let begin = Self.attribute(element, NS.xml, "begin", fallback: "begin")
        let end = Self.attribute(element, NS.xml, "end", fallback: "end")
        let originalStart = Self.parseTime(begin)
        let originalEnd = Self.parseTime(end)

        var state = NodeState()
        for node in element.children {
            if node.kind == .text {
                processTextNode(node, state: &state)
            } else if node.kind == .element {
                processElementNode(node, state: &state)
            }
        }

        if let background = state.backgroundVocal {
            if !state.bgTranslations.isEmpty {
                background.translations = (background.translations ?? []) + state.bgTranslations
            }
            if !state.bgRomanizations.isEmpty {
                background.romanizations = (background.romanizations ?? []) + state.bgRomanizations
            }
        }

        if !state.words.isEmpty {
            state.words[0].text = LyricsParsingText.trimStart(state.words[0].text)
            let last = state.words.count - 1
            state.words[last].text = LyricsParsingText.trimEnd(state.words[last].text)
            state.words[last].endsWithSpace = false
        }

        // Children widen the element's own range; a missing (0) bound takes theirs.
        var startTime = originalStart
        var endTime = originalEnd
        var timed = state.words.map { ($0.startTime, $0.endTime) }
        if let background = state.backgroundVocal { timed.append((background.startTime, background.endTime)) }
        if !timed.isEmpty {
            let minChildStart = timed.map(\.0).min()!
            let maxChildEnd = max(0, timed.map(\.1).max()!)
            if startTime == 0 || (minChildStart > 0 && minChildStart < startTime) { startTime = minChildStart }
            if endTime == 0 || maxChildEnd > endTime { endTime = maxChildEnd }
        }

        let text = LyricsParsingText.collapsingWhitespace(state.fullText, trim: true)
        if state.words.isEmpty, !text.isEmpty, begin != nil || end != nil {
            state.words.append(Syllable(text: text, startTime: originalStart > 0 ? originalStart : startTime,
                                        endTime: originalEnd > 0 ? originalEnd : endTime))
        }

        return Content(text: text, startTime: startTime, endTime: endTime,
                       words: state.words.isEmpty ? nil : state.words,
                       translations: state.translations.isEmpty ? nil : state.translations,
                       romanizations: state.romanizations.isEmpty ? nil : state.romanizations,
                       backgroundVocal: state.backgroundVocal)
    }

    private func processTextNode(_ node: XMLNodeTree, state: inout NodeState) {
        let raw = node.text
        let isFormatting = raw.unicodeScalars.contains("\n")
        if isFormatting, LyricsParsingText.isBlank(raw) { return }
        let normalized = LyricsParsingText.collapsingWhitespace(raw, trim: false)
        state.fullText += normalized
        if !isFormatting, !normalized.isEmpty, LyricsParsingText.isBlank(normalized), !state.words.isEmpty {
            state.words[state.words.count - 1].endsWithSpace = true
        }
    }

    private func processElementNode(_ element: XMLNodeTree, state: inout NodeState) {
        if Self.attribute(element, NS.tts, "ruby", fallback: "tts:ruby") == "container" {
            processRubyElement(element, state: &state)
            return
        }
        switch Self.attribute(element, NS.ttm, "role") {
        case "x-bg":
            state.backgroundVocal = parseBackgroundVocal(element)
        case "x-translation":
            let content = parseInlineSubContent(element)
            state.translations += content.main.map { [$0] } ?? []
            state.bgTranslations += content.background.map { [$0] } ?? []
        case "x-roman":
            let content = parseInlineSubContent(element)
            state.romanizations += content.main.map { [$0] } ?? []
            state.bgRomanizations += content.background.map { [$0] } ?? []
        default:
            processWordElement(element, state: &state)
        }
    }

    private func processRubyElement(_ container: XMLNodeTree, state: inout NodeState) {
        let (obscene, emptyBeat) = Self.wordFlags(container)
        var baseText = ""
        var rubyTags: [LyricRuby] = []
        for child in Self.childElements(container) {
            switch Self.attribute(child, NS.tts, "ruby", fallback: "tts:ruby") {
            case "base":
                baseText = LyricsParsingText.collapsingWhitespace(child.textContent, trim: false)
            case "textContainer":
                for tag in Self.childElements(child)
                    where Self.attribute(tag, NS.tts, "ruby", fallback: "tts:ruby") == "text" {
                    let begin = Self.attribute(tag, NS.xml, "begin", fallback: "begin")
                    let end = Self.attribute(tag, NS.xml, "end", fallback: "end")
                    let text = LyricsParsingText.collapsingWhitespace(tag.textContent, trim: true)
                    if !text.isEmpty, let begin, !begin.isEmpty, let end, !end.isEmpty {
                        rubyTags.append(LyricRuby(startTime: Self.parseTime(begin), endTime: Self.parseTime(end),
                                                  word: text))
                    }
                }
            default:
                break
            }
        }
        guard !baseText.isEmpty else { return }
        state.fullText += baseText

        let text = LyricsParsingText.trim(baseText)
        guard !text.isEmpty else { return }
        if let first = baseText.unicodeScalars.first, LyricsParsingText.isWhitespace(first), !state.words.isEmpty {
            state.words[state.words.count - 1].endsWithSpace = true
        }
        state.words.append(Syllable(
            text: text,
            startTime: rubyTags.map(\.startTime).min() ?? 0,
            endTime: rubyTags.map(\.endTime).max() ?? 0,
            endsWithSpace: baseText.unicodeScalars.last.map(LyricsParsingText.isWhitespace) ?? false,
            ruby: rubyTags.isEmpty ? nil : rubyTags,
            obscene: obscene,
            emptyBeat: emptyBeat))
    }

    private func processWordElement(_ element: XMLNodeTree, state: inout NodeState) {
        let begin = Self.attribute(element, NS.xml, "begin", fallback: "begin")
        let end = Self.attribute(element, NS.xml, "end", fallback: "end")
        let (obscene, emptyBeat) = Self.wordFlags(element)
        let raw = element.textContent
        let normalized = LyricsParsingText.collapsingWhitespace(raw, trim: false)
        state.fullText += normalized

        guard let begin, !begin.isEmpty, let end, !end.isEmpty else { return }
        let isFormatting = raw.unicodeScalars.contains("\n")
        let startsWithSpace = !isFormatting && normalized.unicodeScalars.first.map(LyricsParsingText.isWhitespace) == true
        let endsWithSpace = !isFormatting && normalized.unicodeScalars.last.map(LyricsParsingText.isWhitespace) == true
        if startsWithSpace, !state.words.isEmpty { state.words[state.words.count - 1].endsWithSpace = true }

        let text = LyricsParsingText.trim(normalized)
        guard !text.isEmpty else { return }
        state.words.append(Syllable(text: text, startTime: Self.parseTime(begin), endTime: Self.parseTime(end),
                                    endsWithSpace: endsWithSpace, obscene: obscene, emptyBeat: emptyBeat))
    }

    /// Background vocals drop their outer half- or full-width parentheses.
    private func parseBackgroundVocal(_ element: XMLNodeTree) -> Content {
        let content = parseCommonContent(element)
        content.backgroundVocal = nil
        content.text = Self.trimParentheses(content.text, leading: true, trailing: true)
        if var words = content.words, !words.isEmpty {
            words[0].text = LyricsParsingText.trimStart(Self.trimParentheses(words[0].text, leading: true,
                                                                             trailing: false))
            let last = words.count - 1
            words[last].text = LyricsParsingText.trimEnd(Self.trimParentheses(words[last].text, leading: false,
                                                                              trailing: true))
            content.words = words
        }
        return content
    }

    /// Inline translations and romanizations never carry word timing; only the sidecar does.
    private func parseInlineSubContent(_ element: XMLNodeTree) -> (main: SubContent?, background: SubContent?) {
        extractSubContent(parseCommonContent(element), language: Self.attribute(element, NS.xml, "lang"),
                          ignoreWords: true)
    }

    // MARK: Values

    private static func wordFlags(_ element: XMLNodeTree) -> (obscene: Bool, emptyBeat: Int?) {
        let obscene = attribute(element, NS.amll, "obscene", fallback: "amll:obscene") == "true"
        let emptyBeat = attribute(element, NS.amll, "empty-beat", fallback: "amll:empty-beat")
            .flatMap { $0.isEmpty ? nil : LyricsParsingText.parseInt($0) }
        return (obscene, emptyBeat)
    }

    private static func trimParentheses(_ text: String, leading: Bool, trailing: Bool) -> String {
        var scalars = Substring(text).unicodeScalars[...]
        if leading { scalars = scalars.drop { $0 == "(" || $0 == "（" } }
        if trailing {
            while let last = scalars.last, last == ")" || last == "）" { scalars = scalars.dropLast() }
        }
        return String(scalars)
    }

    /// `12.5s`, `hh:mm:ss.fff`, `mm:ss.fff` or `ss.fff` in milliseconds; anything else is 0.
    static func parseTime(_ value: String?) -> Int {
        guard let value else { return 0 }
        let text = LyricsParsingText.trim(value)
        guard !text.isEmpty else { return 0 }
        if text.hasSuffix("s") {
            let number = LyricsParsingText.trim(text.dropLast())
            return milliseconds(number.isEmpty ? 0 : Double(number))
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = clockTime.firstMatch(in: text, range: range),
              let secondsRange = Range(match.range(at: 3), in: text),
              let seconds = Double(text[secondsRange]) else { return 0 }
        func part(_ index: Int) -> Double? {
            guard let range = Range(match.range(at: index), in: text) else { return 0 }
            return Double(text[range])
        }
        guard let minutes = part(2), let hours = part(1) else { return 0 }
        return milliseconds(hours * 3600 + minutes * 60 + seconds)
    }

    /// `Math.round(seconds * 1000)`, with non-finite or absurd values treated as missing.
    private static func milliseconds(_ seconds: Double?) -> Int {
        guard let seconds else { return 0 }
        let value = (seconds * 1000 + 0.5).rounded(.down)
        guard value.isFinite, abs(value) < 1e15 else { return 0 }
        return Int(value)
    }

    // MARK: DOM helpers (xmldom `getElementsByTagName*` / `getAttr` semantics)

    private static func childElements(_ element: XMLNodeTree) -> [XMLNodeTree] {
        element.childElements
    }

    /// Descendants (and the element itself) whose qualified name is `name`, in document order.
    private static func elements(in element: XMLNodeTree, named name: String) -> [XMLNodeTree] {
        elements(in: element) { $0.name == name }
    }

    private static func elements(in element: XMLNodeTree, namespace: String, localName name: String) -> [XMLNodeTree] {
        elements(in: element) { $0.uri == namespace && $0.localName == name }
    }

    private static func elements(in element: XMLNodeTree, where matches: (XMLNodeTree) -> Bool) -> [XMLNodeTree] {
        var result: [XMLNodeTree] = []
        func visit(_ node: XMLNodeTree) {
            if matches(node) { result.append(node) }
            for child in childElements(node) { visit(child) }
        }
        visit(element)
        return result
    }

    /// Namespaced attribute, then the literal fallback name, then any attribute with that local
    /// name (lenient toward prefix and namespace mistakes, as the source is).
    static func attribute(_ element: XMLNodeTree, _ namespace: String, _ name: String,
                          fallback: String? = nil) -> String? {
        let attributes = element.attributes
        if let value = attributes.first(where: { $0.uri == namespace && $0.localName == name })?.value,
           !value.isEmpty {
            return value
        }
        if let fallback, let value = attributes.first(where: { $0.name == fallback })?.value, !value.isEmpty {
            return value
        }
        return attributes.first { $0.localName == name }?.value
    }
}

// MARK: - AMLL conversion (`toAmllLyrics`)

private nonisolated enum TTMLConverter {
    static func lyrics(_ result: (metadata: Metadata, lines: [Content])) -> LyricParseResult {
        var lines: [LyricLine] = []
        var lastPersonAgentID: String?
        var lastPersonIsDuet = false
        for line in result.lines {
            let agentID = line.agentID ?? "v1"
            let type = result.metadata.agents[agentID]?.type
            // Apple Music duet sides: a group is never a duet and does not affect alternation; the
            // first person is the main side unless typed `other`; each new person flips sides.
            var isDuet = false
            if type != "group" {
                if lastPersonAgentID == nil {
                    isDuet = type == "other"
                    lastPersonAgentID = agentID
                    lastPersonIsDuet = isDuet
                } else if lastPersonAgentID == agentID {
                    isDuet = lastPersonIsDuet
                } else {
                    isDuet = !lastPersonIsDuet
                    lastPersonAgentID = agentID
                    lastPersonIsDuet = isDuet
                }
            }
            lines.append(convert(line, isBG: false, isDuet: isDuet))
            if let background = line.backgroundVocal { lines.append(convert(background, isBG: true, isDuet: isDuet)) }
        }
        return LyricParseResult(lines: lines, metadata: metadata(result.metadata))
    }

    private static func convert(_ source: Content, isBG: Bool, isDuet: Bool) -> LyricLine {
        var words = source.words.map { $0.map(word) } ?? []
        if words.isEmpty {
            words = [LyricWord(startTime: source.startTime, endTime: source.endTime, word: source.text)]
        }
        let translations = (source.translations ?? []).map {
            LyricAuxiliaryText(language: $0.language, text: $0.text, words: ($0.words ?? []).map(word))
        }
        let romanizations = (source.romanizations ?? []).map { romanization in
            let romanWords = romanization.words ?? []
            return LyricAuxiliaryText(language: romanization.language, text: romanization.text,
                                      words: romanWords.map(word),
                                      alignedWords: romanWords.isEmpty ? [] : align(words, romanWords))
        }
        if let aligned = romanizations.first?.alignedWords, !aligned.isEmpty {
            for index in words.indices { words[index].romanWord = aligned[index] }
        }
        let firstRomanization = source.romanizations?.first
        return LyricLine(
            words: words,
            translatedLyric: translations.first?.text ?? "",
            romanLyric: (firstRomanization?.words ?? []).isEmpty ? firstRomanization?.text ?? "" : "",
            translations: translations,
            romanizations: romanizations,
            isBG: isBG,
            isDuet: isDuet,
            startTime: source.startTime,
            endTime: source.endTime)
    }

    private static func word(_ syllable: Syllable) -> LyricWord {
        LyricWord(startTime: syllable.startTime, endTime: syllable.endTime,
                  word: syllable.text + (syllable.endsWithSpace ? " " : ""),
                  obscene: syllable.obscene, emptyBeat: syllable.emptyBeat, ruby: syllable.ruby ?? [])
    }

    /// Matches each main word to a romanization syllable: an equal start (±2 ms) wins at once,
    /// otherwise the best time overlap (IoU ≥ 0.1). Search moves forward only.
    private static func align(_ words: [LyricWord], _ romanWords: [Syllable]) -> [String] {
        let fastTrackTolerance = 2
        let minimumIoU = 0.1
        var aligned = Array(repeating: "", count: words.count)
        var searchStart = 0
        for (index, main) in words.enumerated() {
            var bestIoU = 0.0
            var bestMatch: Int?
            var fastTracked = false
            var candidate = searchStart
            while candidate < romanWords.count {
                let sub = romanWords[candidate]
                if abs(main.startTime - sub.startTime) <= fastTrackTolerance {
                    aligned[index] = sub.text
                    searchStart = candidate + 1
                    fastTracked = true
                    break
                }
                let intersection = max(0, min(main.endTime, sub.endTime) - max(main.startTime, sub.startTime))
                if intersection > 0 {
                    let union = max(1, max(main.endTime, sub.endTime) - min(main.startTime, sub.startTime))
                    let iou = Double(intersection) / Double(union)
                    if iou > bestIoU {
                        bestIoU = iou
                        bestMatch = candidate
                    }
                }
                if sub.startTime >= main.endTime { break }
                candidate += 1
            }
            if !fastTracked, let bestMatch, bestIoU >= minimumIoU {
                aligned[index] = romanWords[bestMatch].text
                searchStart = bestMatch + 1
            }
        }
        return aligned
    }

    private static func metadata(_ source: Metadata) -> [LyricMetadataEntry] {
        // The source emits its always-present arrays even when empty.
        var entries = [
            LyricMetadataEntry(key: "musicName", values: source.title),
            LyricMetadataEntry(key: "artists", values: source.artist),
            LyricMetadataEntry(key: "album", values: source.album),
            LyricMetadataEntry(key: "isrc", values: source.isrc),
            LyricMetadataEntry(key: "ttmlAuthorGithub", values: source.authorIDs),
            LyricMetadataEntry(key: "ttmlAuthorGithubLogin", values: source.authorNames),
        ]
        if let language = source.language { entries.append(LyricMetadataEntry(key: "language", values: [language])) }
        if let timingMode = source.timingMode {
            entries.append(LyricMetadataEntry(key: "timingMode", values: [timingMode]))
        }
        entries.append(LyricMetadataEntry(key: "songwriters", values: source.songwriters))
        for key in ["ncmMusicId", "qqMusicId", "spotifyId", "appleMusicId"] {
            if let values = source.platformIDs[key] { entries.append(LyricMetadataEntry(key: key, values: values)) }
        }
        entries += source.rawProperties.map { LyricMetadataEntry(key: $0.key, values: $0.values) }
        return entries
    }
}
