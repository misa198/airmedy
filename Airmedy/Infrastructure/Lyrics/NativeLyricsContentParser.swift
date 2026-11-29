import Foundation

nonisolated struct NativeLyricsContentParser: LyricsContentParser {
    private static let markup = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<\?[\s\S]*?\?>|<!DOCTYPE|</?([^\s<>/!?'"]++)(?:[^<>'"]++|"[^"]*+"|'[^']*+')*+>"#)
    private static let blockElements: Set<String> = [
        "tt", "head", "body", "div", "styling", "layout", "metadata", "iTunesMetadata",
        "translations", "translation", "transliterations", "transliteration"
    ]

    func parse(_ content: String, format: LyricsFormat) throws -> LyricParseResult {
        switch format {
        case .ttml: try TTMLLyricsParser.parse(content)
        case .lrc, .spl: LrcLyricsParser.parse(content)
        case .plainText: LyricParseResult(lines: [], metadata: [])
        case .yrc: DurationLyricsParser.parse(content, format: .yrc)
        case .qrc: DurationLyricsParser.parse(content, format: .qrc)
        case .lyl: LyricifyLinesParser.parse(content)
        case .lys: LyricifySyllableParser.parse(content)
        case .lqe: LyricifySyllableParser.parseQuickExport(content)
        }
    }

    /// Use the declared parser after checking signatures that permissive parsers may also accept.
    func matchesFormat(_ content: String, format: LyricsFormat) throws -> Bool {
        try Task.checkCancellation()
        if format == .plainText { return true }
        if format != .ttml, let detected = try detectAdditionalFormat(content), detected != format { return false }
        do {
            let parsed = try parse(content, format: format)
            try Task.checkCancellation()
            return parsed.lines.contains(where: \.hasTimedText)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return false
        }
    }

    func detectAdditionalFormat(_ content: String) throws -> LyricsFormat? {
        var candidate: LyricsFormat?
        for rawLine in content.unicodeScalars.split(separator: "\n") {
            try Task.checkCancellation()
            let line = LyricsParsingText.trim(String(String.UnicodeScalarView(rawLine)))
            if line == "[Lyricify Quick Export]" || (line.hasPrefix("[lyrics:") && line.hasSuffix("]")) {
                return .lqe
            }
            if line == "[type:LyricifyLines]" { return .lyl }
            // A numeric line header is shared by YRC, QRC, and Lyricify Lines.
            guard candidate == nil || candidate == .lyl else { continue }
            if line.prefixMatch(of: #/\[[0-9]+,[0-9]+\]/#) != nil {
                if line.contains(#/\([0-9]+,[0-9]+,0\)/#) {
                    candidate = .yrc
                } else if line.contains(#/\([0-9]+,[0-9]+\)/#) {
                    candidate = .qrc
                } else {
                    candidate = .lyl
                }
            } else if line.prefixMatch(of: #/\[[0-9]+\]/#) != nil,
                      line.contains(#/\([0-9]+,[0-9]+\)/#) {
                candidate = .lys
            }
        }
        return candidate
    }

    func indentTTML(_ content: String) throws -> String {
        let validator = XMLParser(data: Data(content.utf8))
        validator.shouldResolveExternalEntities = false
        guard validator.parse(), validator.parserError == nil else { throw CocoaError(.fileReadCorruptFile) }

        // Keep lyric paragraphs and sidecar text intact, including spaces between timed spans.
        let source = content as NSString
        let matches = Self.markup.matches(in: content, range: NSRange(location: 0, length: source.length))
        var result = ""
        var cursor = 0
        var depth = 0
        var inlineDepth: Int?
        for match in matches {
            try Task.checkCancellation()
            let range = match.range
            let tag = source.substring(with: range)
            guard tag != "<!DOCTYPE" else { throw CocoaError(.fileReadCorruptFile) }
            let nameRange = match.range(at: 1)
            let closes = tag.hasPrefix("</")
            let opens = nameRange.location != NSNotFound && !closes && !tag.hasSuffix("/>")
            if closes { depth -= 1 }
            guard (0...256).contains(depth) else { throw CocoaError(.fileReadCorruptFile) }

            if let start = inlineDepth {
                if closes, depth == start {
                    result += source.substring(with: NSRange(location: cursor, length: NSMaxRange(range) - cursor))
                    cursor = NSMaxRange(range)
                    inlineDepth = nil
                }
            } else {
                let gap = source.substring(with: NSRange(location: cursor, length: range.location - cursor))
                if gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !result.isEmpty { result += "\n" }
                    result += String(repeating: "  ", count: depth)
                } else {
                    result += gap
                }
                result += tag
                cursor = NSMaxRange(range)

                if opens {
                    let name = source.substring(with: nameRange).split(separator: ":").last.map(String.init) ?? ""
                    if !Self.blockElements.contains(name) { inlineDepth = depth }
                }
            }
            if opens { depth += 1 }
        }
        result += source.substring(from: cursor)
        return result
    }
}
