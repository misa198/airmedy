import Foundation

nonisolated enum LrcLyricsParser {
    /// `999:59.999`, the largest LRC-family timestamp.
    static let maxTimestamp = 999 * 60_000 + 59 * 1000 + 999

    static func parse(_ text: String) -> LyricParseResult {
        var parser = Parser()
        for rawLine in text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            parser.consume(LyricsParsingText.trim(String(String.UnicodeScalarView(rawLine))))
        }
        return parser.finish()
    }
}

private nonisolated enum Token {
    case time(Int)
    case text(String)

    var text: String? {
        if case let .text(value) = self { value } else { nil }
    }

    var time: Int? {
        if case let .time(value) = self { value } else { nil }
    }
}

private nonisolated struct Word {
    var word: String
    var startTime: Int
    var endTime: Int
}

/// Reference type so translations can target a line by identity, as the source's `Map` does.
private nonisolated final class Line {
    var startTime: Int
    var endTime: Int
    var words: [Word]
    var isBG = false
    var translations: [String] = []

    init(startTime: Int, endTime: Int, words: [Word]) {
        self.startTime = startTime
        self.endTime = endTime
        self.words = words
    }
}

private nonisolated struct LineFeatures {
    var firstTextIndex: Int?
    var isWordSync: Bool
    var isBG: Bool
    var text: String
}

private nonisolated struct Parser {
    private static let timestamp = try! NSRegularExpression(
        pattern: #"(?:\[|<)([0-9]{1,3}):([0-9]{1,2})(?:[:.]([0-9]{1,6}))?(?:\]|>)"#)
    private static let metadataLine = try! NSRegularExpression(pattern: #"^\[\s*([a-zA-Z]+)\s*:\s*(.*?)\s*\]$"#)

    private var metadata: [LyricMetadataEntry] = []
    private var lines: [Line] = []
    /// The previous main line group (a repeated `[t1][t2]text` line yields several).
    private var lastMainLines: [Line] = []
    /// The earliest line seen at each start time; timed translations may follow any earlier line.
    private var mainLinesByStartTime: [Int: Line] = [:]

    mutating func consume(_ line: String) {
        guard !line.isEmpty else { return }
        // Comments are dropped only when the line starts with a marker.
        if line.unicodeScalars.starts(with: "#".unicodeScalars) || line.unicodeScalars.starts(with: "//".unicodeScalars) {
            return
        }
        if let pair = Self.metadataPair(line) {
            merge(key: pair.key, value: pair.value)
            return
        }

        let tokens = Self.tokenize(line)
        // An untimed line translates the line group right before it.
        if tokens.allSatisfy({ $0.text != nil }) {
            _ = appendTranslation(line, baseTimes: [])
            return
        }

        let features = Self.features(tokens)
        // A timestamp-only line is the explicit end time of the previous line group.
        if LyricsParsingText.isBlank(features.text) {
            appendExplicitEndTime(tokens)
            return
        }

        let newLines = features.isWordSync ? parseWordSyncLine(tokens, features) : parsePlainLines(tokens, features)
        guard !newLines.isEmpty else { return }
        if features.isBG {
            for line in newLines {
                line.isBG = true
                Self.trimBackgroundVocalParentheses(&line.words)
            }
        }
        lines.append(contentsOf: newLines)
        lastMainLines = newLines
        for line in newLines where mainLinesByStartTime[line.startTime] == nil {
            mainLinesByStartTime[line.startTime] = line
        }
    }

    func finish() -> LyricParseResult {
        // Repeated lines were expanded, so restore time order (stable, like `Array.sort`).
        let sorted = lines.enumerated()
            .sorted { ($0.element.startTime, $0.offset) < ($1.element.startTime, $1.offset) }
            .map(\.element)
        Self.resolveEndTimes(sorted)
        let output = sorted.map { line in
            LyricLine(
                words: line.words.map { LyricWord(startTime: $0.startTime, endTime: $0.endTime, word: $0.word) },
                translatedLyric: line.translations.first ?? "",
                translations: line.translations.map { LyricAuxiliaryText(language: nil, text: $0) },
                isBG: line.isBG,
                startTime: line.startTime,
                endTime: line.endTime)
        }
        return LyricParseResult(lines: output, metadata: metadata)
    }

    // MARK: Metadata

    private static func metadataPair(_ line: String) -> (key: String, value: String)? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = metadataLine.firstMatch(in: line, range: range),
              let key = Range(match.range(at: 1), in: line), let value = Range(match.range(at: 2), in: line)
        else { return nil }
        let trimmed = LyricsParsingText.trim(line[value])
        return trimmed.isEmpty ? nil : (line[key].lowercased(), trimmed)
    }

    /// Repeated keys merge their values in order without duplicates.
    private mutating func merge(key: String, value: String) {
        if let index = metadata.firstIndex(where: { $0.key == key }) {
            if !metadata[index].values.contains(value) { metadata[index].values.append(value) }
        } else {
            metadata.append(LyricMetadataEntry(key: key, values: [value]))
        }
    }

    // MARK: Lines

    private static func tokenize(_ line: String) -> [Token] {
        let source = line as NSString
        var tokens: [Token] = []
        var lastIndex = 0
        for match in timestamp.matches(in: line, range: NSRange(location: 0, length: source.length)) {
            if match.range.location > lastIndex {
                tokens.append(.text(source.substring(with: NSRange(location: lastIndex,
                                                                   length: match.range.location - lastIndex))))
            }
            let milliseconds = match.range(at: 3).location == NSNotFound ? "" : source.substring(with: match.range(at: 3))
            tokens.append(.time(timestampValue(minutes: source.substring(with: match.range(at: 1)),
                                               seconds: source.substring(with: match.range(at: 2)),
                                               milliseconds: milliseconds)))
            lastIndex = NSMaxRange(match.range)
        }
        if lastIndex < source.length {
            tokens.append(.text(source.substring(from: lastIndex)))
        }
        return tokens
    }

    /// Short millisecond parts are right-padded (`.1` is 100 ms); longer ones are truncated.
    private static func timestampValue(minutes: String, seconds: String, milliseconds: String) -> Int {
        Int(minutes)! * 60_000 + Int(seconds)! * 1000 + Int(String((milliseconds + "000").prefix(3)))!
    }

    private static func features(_ tokens: [Token]) -> LineFeatures {
        let firstTextIndex = tokens.firstIndex { $0.text != nil }
        // A word-synced line needs a leading timestamp and a timestamp after its first text.
        var isWordSync = false
        if let firstTextIndex, firstTextIndex > 0 {
            isWordSync = tokens[(firstTextIndex + 1)...].contains { $0.time != nil }
        }
        let text = tokens.compactMap(\.text).joined()
        return LineFeatures(firstTextIndex: firstTextIndex, isWordSync: isWordSync,
                            isBG: isBackgroundVocalText(text), text: text)
    }

    /// The whole text is wrapped in half- or full-width parentheses with something inside.
    private static func isBackgroundVocalText(_ text: String) -> Bool {
        guard text.utf16.count > 2, let first = text.unicodeScalars.first, let last = text.unicodeScalars.last else {
            return false
        }
        return (first == "(" || first == "（") && (last == ")" || last == "）")
    }

    private static func trimBackgroundVocalParentheses(_ words: inout [Word]) {
        guard !words.isEmpty else { return }
        words[0].word = String(String.UnicodeScalarView(words[0].word.unicodeScalars.dropFirst()))
        let last = words.count - 1
        words[last].word = String(String.UnicodeScalarView(words[last].word.unicodeScalars.dropLast()))
    }

    private static func isWordSyncLyric(_ words: [Word], startTime: Int) -> Bool {
        guard let first = words.first else { return false }
        return words.count > 1 || first.startTime != startTime
    }

    /// Records `text` as a translation when its timing matches lines already seen.
    private mutating func appendTranslation(_ text: String, baseTimes: [Int]) -> Bool {
        guard !LyricsParsingText.isBlank(text) else { return false }
        let targets: [Line]
        if baseTimes.isEmpty {
            targets = lastMainLines
        } else {
            // A repeated-line translation needs a host for every timestamp.
            var matched: [Line] = []
            for time in baseTimes {
                guard let line = mainLinesByStartTime[time] else { return false }
                matched.append(line)
            }
            targets = matched
        }
        guard !targets.isEmpty else { return false }
        for line in targets { line.translations.append(text) }
        return true
    }

    /// Ends only the last line of the previous group, and only when it has no end time yet and
    /// the timestamp is after its start.
    private func appendExplicitEndTime(_ tokens: [Token]) {
        guard let endTime = tokens.last(where: { $0.time != nil })?.time, let line = lastMainLines.last,
              line.endTime == -1, endTime > line.startTime else { return }
        line.endTime = endTime
    }

    private mutating func parsePlainLines(_ tokens: [Token], _ features: LineFeatures) -> [Line] {
        var baseTimes: [Int] = []
        for token in tokens[..<(features.firstTextIndex ?? tokens.count)] {
            if let time = token.time, !baseTimes.contains(time) { baseTimes.append(time) }
        }
        if !features.isBG, appendTranslation(features.text, baseTimes: baseTimes) { return [] }
        return baseTimes.map {
            Line(startTime: $0, endTime: -1, words: [Word(word: features.text, startTime: $0, endTime: -1)])
        }
    }

    private mutating func parseWordSyncLine(_ tokens: [Token], _ features: LineFeatures) -> [Line] {
        guard let firstTextIndex = features.firstTextIndex, let baseTime = tokens.first?.time,
              let delayTime = tokens[firstTextIndex - 1].time else { return [] }
        if !features.isBG, appendTranslation(features.text, baseTimes: [baseTime]) { return [] }

        // The first syllable starts at the last timestamp before the text; earlier repeated-line
        // timestamps are ignored for word-synced lines.
        var syllables: [Word] = []
        var explicitEnd: Int?
        var currentText = ""
        var syllableStart = delayTime
        for index in firstTextIndex..<tokens.count {
            switch tokens[index] {
            case let .text(value):
                currentText += value
            case let .time(time):
                if !currentText.isEmpty {
                    syllables.append(Word(word: currentText, startTime: syllableStart, endTime: time))
                    currentText = ""
                }
                syllableStart = time
                if index == tokens.count - 1 { explicitEnd = time }
            }
        }
        if !currentText.isEmpty {
            syllables.append(Word(word: currentText, startTime: syllableStart, endTime: -1))
        }
        let words = Self.isWordSyncLyric(syllables, startTime: baseTime)
            ? syllables : [Word(word: features.text, startTime: baseTime, endTime: -1)]
        return [Line(startTime: baseTime, endTime: explicitEnd ?? -1, words: words)]
    }

    /// Open line ends take the next line's start; the last line-synced line gets the maximum
    /// timestamp; a trailing open syllable on the last line lasts one second.
    private static func resolveEndTimes(_ lines: [Line]) {
        for (index, line) in lines.enumerated() {
            let isLastLine = index == lines.count - 1
            if line.endTime == -1 {
                if isLastLine, !isWordSyncLyric(line.words, startTime: line.startTime) {
                    line.endTime = LrcLyricsParser.maxTimestamp
                } else if !isLastLine {
                    line.endTime = lines[index + 1].startTime
                }
            }
            for wordIndex in line.words.indices where line.words[wordIndex].endTime == -1 {
                if wordIndex + 1 < line.words.count {
                    line.words[wordIndex].endTime = line.words[wordIndex + 1].startTime
                } else if isLastLine, line.endTime == -1 {
                    line.words[wordIndex].endTime = line.words[wordIndex].startTime + 1000
                    line.endTime = line.words[wordIndex].endTime
                } else {
                    line.words[wordIndex].endTime = line.endTime
                }
            }
        }
    }
}
