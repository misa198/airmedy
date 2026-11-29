/// Swift port of parseLyl from Apple Music-like Lyrics. See NOTICES.
nonisolated enum LyricifyLinesParser {
    static func parse(_ text: String) -> LyricParseResult {
        let lines = text.unicodeScalars.split(separator: "\n").compactMap { rawLine in
            parseLine(LyricsParsingText.trim(String(String.UnicodeScalarView(rawLine))))
        }
        return LyricParseResult(lines: lines, metadata: [])
    }

    private static func parseLine(_ line: String) -> LyricLine? {
        guard let match = line.wholeMatch(of: #/\[([0-9]+),([0-9]+)\](.*)/#),
              let startTime = Int(match.1), let endTime = Int(match.2),
              endTime > startTime else { return nil }
        let background = match.3.wholeMatch(of: #/[(（](.+)[)）]/#)
        let text = LyricsParsingText.trim(background?.1 ?? match.3)
        guard !text.isEmpty else { return nil }
        let word = LyricWord(startTime: startTime, endTime: endTime, word: text)
        return LyricLine(words: [word], isBG: background != nil, startTime: startTime, endTime: endTime)
    }
}
