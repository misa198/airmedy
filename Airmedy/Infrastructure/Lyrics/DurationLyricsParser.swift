import Foundation

/// Swift port of parseYrc and parseQrc from Apple Music-like Lyrics. See NOTICES.
nonisolated enum DurationLyricsParser {
    enum Format {
        case yrc
        case qrc
    }

    private static let lineStamp = try! NSRegularExpression(pattern: #"^\[([0-9]+),([0-9]+)\]"#)
    private static let yrcWordStamp = try! NSRegularExpression(pattern: #"\(([0-9]+),([0-9]+),0\)"#)
    private static let qrcWordStamp = try! NSRegularExpression(pattern: #"\(([0-9]+),([0-9]+)\)"#)

    static func parse(_ text: String, format: Format) -> LyricParseResult {
        let lines = text.unicodeScalars.split(separator: "\n").compactMap { rawLine in
            parseLine(LyricsParsingText.trim(String(String.UnicodeScalarView(rawLine))), format: format)
        }
        return LyricParseResult(lines: lines, metadata: [])
    }

    private static func parseLine(_ line: String, format: Format) -> LyricLine? {
        let source = line as NSString
        let range = NSRange(location: 0, length: source.length)
        guard let header = lineStamp.firstMatch(in: line, range: range),
              let timing = Self.timing(header, in: source) else { return nil }
        let content = LyricsParsingText.trimStart(source.substring(from: NSMaxRange(header.range)))
        guard var words = parseWords(content, format: format), !words.isEmpty else { return nil }
        let isBG = backgroundVocals(&words)
        return LyricLine(words: words, isBG: isBG, startTime: timing.start, endTime: timing.end)
    }

    static func parseWords(_ content: String, format: Format, keepingEmptyWords: Bool = false) -> [LyricWord]? {
        let body = content as NSString
        let wordStamp = format == .yrc ? yrcWordStamp : qrcWordStamp
        let stamps = wordStamp.matches(in: content, range: NSRange(location: 0, length: body.length))
        var words: [LyricWord] = []
        // YRC puts each stamp before its text. QRC puts it after the text.
        for (index, stamp) in stamps.enumerated() {
            guard let wordTiming = Self.timing(stamp, in: body) else { return nil }
            let start: Int
            let end: Int
            switch format {
            case .yrc:
                start = NSMaxRange(stamp.range)
                end = index + 1 < stamps.count ? stamps[index + 1].range.location : body.length
            case .qrc:
                start = index > 0 ? NSMaxRange(stamps[index - 1].range) : 0
                end = stamp.range.location
            }
            if start < end || keepingEmptyWords {
                words.append(LyricWord(startTime: wordTiming.start, endTime: wordTiming.end,
                                       word: body.substring(with: NSRange(location: start, length: end - start))))
            }
        }
        return words
    }

    static func backgroundVocals(_ words: inout [LyricWord], explicit: Bool? = nil) -> Bool {
        guard let lastIndex = words.indices.last else { return false }
        let first = words[0].word.unicodeScalars.first
        let last = words[lastIndex].word.unicodeScalars.last
        let opens = first == "(" || first == "（"
        let closes = last == ")" || last == "）"
        guard explicit ?? (opens && closes) else { return false }
        if opens {
            words[0].word = String(words[0].word.unicodeScalars.dropFirst())
        }
        if closes {
            words[lastIndex].word = String(words[lastIndex].word.unicodeScalars.dropLast())
        }
        return true
    }

    private static func timing(_ stamp: NSTextCheckingResult, in source: NSString) -> (start: Int, end: Int)? {
        guard let start = Int(source.substring(with: stamp.range(at: 1))),
              let duration = Int(source.substring(with: stamp.range(at: 2))) else { return nil }
        let (end, overflow) = start.addingReportingOverflow(duration)
        return overflow ? nil : (start, end)
    }
}
