nonisolated protocol LyricsContentParser: Sendable {
    func parse(_ content: String, format: LyricsFormat) throws -> LyricParseResult
    func detectAdditionalFormat(_ content: String) throws -> LyricsFormat?
    func indentTTML(_ content: String) throws -> String
}

nonisolated struct LyricParseResult: Sendable, Equatable {
    var lines: [LyricLine]
    /// `[key, values]` pairs in source order.
    var metadata: [LyricMetadataEntry]

    /// Distinct translation languages in first-seen order; untagged entries are not listed.
    var translationLanguages: [String] { Self.languages(lines.map(\.translations)) }
    /// Distinct romanization languages in first-seen order; untagged entries are not listed.
    var romanizationLanguages: [String] { Self.languages(lines.map(\.romanizations)) }

    private static func languages(_ groups: [[LyricAuxiliaryText]]) -> [String] {
        var seen = Set<String>()
        return groups.joined().compactMap(\.language).filter { seen.insert($0).inserted }
    }
}

nonisolated struct LyricMetadataEntry: Sendable, Equatable {
    var key: String
    var values: [String]
}

nonisolated struct LyricLine: Sendable, Equatable {
    /// Line-synced formats store the whole line as one word.
    var words: [LyricWord] = []
    /// First translation's text (source behavior).
    var translatedLyric = ""
    /// First romanization's text when it has no word timing (source behavior).
    var romanLyric = ""
    /// Every translation of this line, in document order.
    var translations: [LyricAuxiliaryText] = []
    /// Every romanization of this line, in document order.
    var romanizations: [LyricAuxiliaryText] = []
    var isBG = false
    var isDuet = false
    /// Not always the first word's start time.
    var startTime = 0
    /// Not always the last word's end time.
    var endTime = 0

    var hasTimedText: Bool {
        endTime > startTime && words.contains { !$0.word.allSatisfy(\.isWhitespace) }
    }

    var displayRomanization: String {
        if !romanLyric.isEmpty { return romanLyric }
        // Word-timed TTML keeps the full text on the auxiliary track.
        return romanizations.first { !$0.text.isEmpty }?.text ?? ""
    }
}

nonisolated struct LyricWord: Sendable, Equatable {
    var startTime: Int
    var endTime: Int
    var word: String
    /// Aligned text from the first word-timed romanization; empty otherwise.
    var romanWord = ""
    var obscene = false
    var emptyBeat: Int?
    var ruby: [LyricRuby] = []
}

nonisolated struct LyricRuby: Sendable, Equatable {
    var startTime: Int
    var endTime: Int
    var word: String
}

/// One translation or romanization of a line.
nonisolated struct LyricAuxiliaryText: Sendable, Equatable {
    /// BCP-47 code when the format declares one (TTML); `nil` for LRC.
    var language: String?
    var text: String
    /// The auxiliary track's own word timing; empty for line-level content.
    var words: [LyricWord] = []
    /// Romanization only: text aligned to each of the line's `words` (same count, empty string
    /// when nothing matched). Empty for translations and line-level romanizations.
    var alignedWords: [String] = []
}
