import Foundation
import SharedLogic

/// A translation or romanization track offered by a timed lyric (macOS `LyricsAuxiliaryTrackID`).
enum LyricsAuxiliaryKey: Hashable, Sendable {
    case language(String)
    case untagged(Int)

    init?(_ id: (any LyricsAuxiliaryTrackId)?) {
        switch id {
        case let language as LyricsAuxiliaryTrackIdLanguage: self = .language(language.code)
        case let untagged as LyricsAuxiliaryTrackIdUntagged: self = .untagged(Int(untagged.number))
        default: return nil
        }
    }
}

/// The selected romanization and translation; at most one of each.
struct LyricsAuxiliarySelection: Equatable, Sendable {
    var romanization: LyricsAuxiliaryKey?
    var translation: LyricsAuxiliaryKey?
}

/// Playback content prepared by the shared `PrepareLyrics`, copied into Swift values once so
/// rendering does not cross the Kotlin bridge for every row on every frame. Timing rules
/// (`frame`, render times, interlude dots) still come from the shared `LyricsTimeline`.
enum PreparedLyrics: @unchecked Sendable {
    case plain(String)
    case timed(TimedLyrics)

    /// Parses off the caller's executor; throws for invalid lyrics.
    static func prepare(_ lyric: Lyric) throws -> PreparedLyrics {
        let content = try IosLyricsPlugins.shared.prepare(lyric: lyric)
        if let timed = content as? LyricsPlaybackContentTimed {
            return .timed(TimedLyrics(timed))
        }
        return .plain((content as? LyricsPlaybackContentPlain)?.text ?? lyric.content)
    }
}

final class TimedLyrics: @unchecked Sendable {
    enum Row: Hashable, Sendable {
        case group(Int)
        /// The instrumental gap before a group, keyed by that group's index.
        case interlude(Int)
    }

    struct Word: Equatable, Sendable {
        let startTime: Int
        let endTime: Int
        let text: String
    }

    struct Romanization: Equatable, Sendable {
        let text: String
        /// One entry per line word, or empty when the romanization is not word-aligned.
        let alignedWords: [String]
    }

    struct Line: Sendable {
        let words: [Word]
        let isBG: Bool
        let isDuet: Bool
        let romanizations: [LyricsAuxiliaryKey: Romanization]
        let translations: [LyricsAuxiliaryKey: String]
        /// The first romanization and translation in document order, for the Find Lyrics preview.
        let displayRomanization: String
        let displayTranslation: String

        var text: String { words.map(\.text).joined() }

        func romanization(for selection: LyricsAuxiliarySelection) -> Romanization? {
            selection.romanization.flatMap { romanizations[$0] }
        }

        func translation(for selection: LyricsAuxiliarySelection) -> String? {
            selection.translation.flatMap { translations[$0] }
        }
    }

    /// Kotlin timeline values are immutable after preparation.
    struct Group: @unchecked Sendable {
        let lines: [Line]
        /// Milliseconds a tap on the group seeks to.
        let seekTime: Int
        fileprivate let source: LyricsTimeline.Group

        /// Pins time outside every line and word span so idle rows keep identical inputs.
        func renderTime(at milliseconds: Double, trailingDuration: Double = 0) -> Double {
            source.renderTime(milliseconds: milliseconds, trailingDuration: trailingDuration)
        }
    }

    struct Interlude: @unchecked Sendable {
        let nextGroupIndex: Int
        fileprivate let source: LyricsInterlude

        func isDotLit(_ index: Int, at milliseconds: Double) -> Bool {
            source.isDotLit(index: Int32(index), milliseconds: milliseconds)
        }

        func renderTime(at milliseconds: Double) -> Double {
            source.renderTime(milliseconds: milliseconds)
        }

        static var dotCount: Int { Int(LyricsInterlude.companion.DOT_COUNT) }
    }

    struct Frame: Equatable, Sendable {
        var highlighted: Set<Int> = []
        var focus: Row?
    }

    let rows: [Row]
    let groups: [Group]
    let interludes: [Int: Interlude]
    let hasWordTiming: Bool
    let romanizationKeys: [LyricsAuxiliaryKey]
    let translationKeys: [LyricsAuxiliaryKey]
    private let timeline: LyricsTimeline

    init(_ content: LyricsPlaybackContentTimed) {
        let timeline = content.timeline
        let auxiliary = content.auxiliary
        self.timeline = timeline
        hasWordTiming = timeline.hasWordTiming
        let auxiliaryLines = auxiliary.lines
        groups = timeline.groups.enumerated().map { groupIndex, group in
            let lineAuxiliary = auxiliaryLines.indices.contains(groupIndex) ? auxiliaryLines[groupIndex] : []
            let lines = group.lines.enumerated().map { lineIndex, line in
                let extra = lineAuxiliary.indices.contains(lineIndex) ? lineAuxiliary[lineIndex] : nil
                return Line(
                    words: line.words.map { Word(startTime: Int($0.startTime), endTime: Int($0.endTime), text: $0.word) },
                    isBG: line.isBG,
                    isDuet: line.isDuet,
                    romanizations: Self.keyed(extra?.romanizations) { Romanization(text: $0.text, alignedWords: $0.alignedWords) },
                    translations: Self.keyed(extra?.translations) { $0 },
                    displayRomanization: line.displayRomanization,
                    displayTranslation: line.translatedLyric
                )
            }
            return Group(lines: lines, seekTime: Int(group.seekTime), source: group)
        }
        var interludes: [Int: Interlude] = [:]
        rows = timeline.rows.compactMap { row in
            if let row = row as? LyricsTimelineRowInterlude {
                let index = Int(row.gap.nextGroupIndex)
                interludes[index] = Interlude(nextGroupIndex: index, source: row.gap)
                return .interlude(index)
            }
            return (row as? LyricsTimelineRowGroup).map { .group(Int($0.index)) }
        }
        self.interludes = interludes
        romanizationKeys = auxiliary.romanizations.compactMap(LyricsAuxiliaryKey.init)
        translationKeys = auxiliary.translations.compactMap(LyricsAuxiliaryKey.init)
    }

    var hasAuxiliaryTracks: Bool { !romanizationKeys.isEmpty || !translationKeys.isEmpty }

    func hasSelection(_ selection: LyricsAuxiliarySelection) -> Bool {
        selection.romanization.map(romanizationKeys.contains) == true
            || selection.translation.map(translationKeys.contains) == true
    }

    func frame(at milliseconds: Double) -> Frame {
        let frame = timeline.frame(milliseconds: milliseconds)
        let focus: Row? = switch frame.focus {
        case let group as LyricsTimelineRowGroup: .group(Int(group.index))
        case let interlude as LyricsTimelineRowInterlude: .interlude(Int(interlude.gap.nextGroupIndex))
        default: nil
        }
        return Frame(highlighted: Set(frame.highlighted.map(\.intValue)), focus: focus)
    }

    static func wordProgress(startTime: Int, endTime: Int, at milliseconds: Double) -> Double {
        LyricsTimeline.companion.wordProgress(startTime: Int32(clamping: startTime), endTime: Int32(clamping: endTime),
                                              milliseconds: milliseconds)
    }

    private static func keyed<Source, Value>(_ entries: [AnyHashable: Source]?,
                                             _ transform: (Source) -> Value) -> [LyricsAuxiliaryKey: Value] {
        var result: [LyricsAuxiliaryKey: Value] = [:]
        for (key, value) in entries ?? [:] {
            if let key = LyricsAuxiliaryKey(key.base as? any LyricsAuxiliaryTrackId) { result[key] = transform(value) }
        }
        return result
    }
}
