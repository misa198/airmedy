import Foundation

nonisolated struct Lyric: Sendable, Hashable {
    let content: String
    let source: String
    var format: LyricsFormat?
    var credit = ""

    init(content: String, source: String, format: LyricsFormat? = nil, credit: String = "") {
        self.content = content
        self.source = source
        self.format = format
        self.credit = credit
    }

    init(_ result: LyricsSearchResult) {
        self.init(content: result.content, source: result.source, format: result.format, credit: result.credit)
    }
}
