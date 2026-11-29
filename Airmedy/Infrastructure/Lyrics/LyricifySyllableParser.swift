/// Swift port of parseLys and parseLqe from Apple Music-like Lyrics. See NOTICES.
nonisolated enum LyricifySyllableParser {
    private enum Section: String {
        case lyrics
        case translation
        case pronunciation
    }

    static func parse(_ text: String) -> LyricParseResult {
        LyricParseResult(lines: trimmedLines(text).compactMap(parseLine), metadata: [])
    }

    static func parseQuickExport(_ text: String) -> LyricParseResult {
        var sections: [Section: [String]] = [:]
        var section: Section?
        for line in trimmedLines(text) {
            if let header = line.wholeMatch(of: #/\[([a-zA-Z]+):.+\]/#) {
                section = Section(rawValue: String(header.1))
                if let current = section {
                    if sections[current] == nil {
                        sections[current] = []
                    } else {
                        section = nil
                    }
                }
            } else if let section {
                sections[section, default: []].append(line)
            }
        }

        var lines = (sections[.lyrics] ?? []).compactMap(parseLine)
        var translations = auxiliaryText(sections[.translation] ?? [])
        var romanizations = auxiliaryText(sections[.pronunciation] ?? [])
        for index in lines.indices {
            let time = lines[index].startTime
            if let translation = translations[time]?.popFirst() {
                lines[index].translatedLyric = translation
                lines[index].translations = [LyricAuxiliaryText(language: nil, text: translation)]
            }
            if let romanization = romanizations[time]?.popFirst() {
                lines[index].romanLyric = romanization
                lines[index].romanizations = [LyricAuxiliaryText(language: nil, text: romanization)]
            }
        }
        return LyricParseResult(lines: lines, metadata: [])
    }

    private static func parseLine(_ line: String) -> LyricLine? {
        guard let header = line.prefixMatch(of: #/\[([0-9]+)\]/#),
              var words = DurationLyricsParser.parseWords(String(line[header.0.endIndex...]),
                                                         format: .qrc, keepingEmptyWords: true),
              let first = words.first, let last = words.last else { return nil }
        let property = Int(header.1).flatMap { (0...8).contains($0) ? $0 : nil } ?? 0
        let isBG = DurationLyricsParser.backgroundVocals(&words, explicit: property < 3 ? nil : property >= 6)
        return LyricLine(words: words, isBG: isBG, isDuet: property % 3 == 2,
                         startTime: first.startTime, endTime: last.endTime)
    }

    private static func auxiliaryText(_ lines: [String]) -> [Int: ArraySlice<String>] {
        var texts: [Int: ArraySlice<String>] = [:]
        for line in lines {
            guard let match = line.wholeMatch(of: #/\[((?:[0-9]+:)*[0-9]+(?:\.[0-9]+)?)\](.*)/#) else { continue }
            var seconds = 0.0
            for part in match.1.split(separator: ":") {
                seconds = seconds * 60 + (Double(part) ?? .infinity)
            }
            let text = LyricsParsingText.trim(match.2)
            guard let time = Int(exactly: (seconds * 1_000).rounded()), !text.isEmpty else { continue }
            texts[time, default: []].append(text)
        }
        return texts
    }

    private static func trimmedLines(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n").map { line in
            LyricsParsingText.trim(String(String.UnicodeScalarView(line)))
        }
    }
}
