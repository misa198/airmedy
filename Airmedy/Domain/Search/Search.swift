import Foundation

/// Desktop `internal/domain/search.go` document kinds. Raw values are the index `type` keyword.
nonisolated enum SearchDocumentType: String, Sendable, CaseIterable {
    case track, album, artist, playlist, composer
}

nonisolated struct SearchHit: Sendable, Equatable {
    var id: String
    var type: SearchDocumentType
    var score: Double
}

/// One searchable document with folded text, following the desktop Bleve field mapping.
/// Each document is keyed by `{type}:{entity id}`.
nonisolated struct SearchDocument: Sendable, Equatable {
    var type: SearchDocumentType
    var id: String
    var title: String
    var name = ""
    var artistNames: [String] = []
    var albumName = ""
    var genres: [String] = []
    var description = ""

    static func track(id: String, title: String, artists: [String], album: String, genres: [String]) -> Self {
        Self(type: .track, id: id, title: SearchPolicy.fold(title), artistNames: artists.map(SearchPolicy.fold),
             albumName: SearchPolicy.fold(album), genres: genres.map(SearchPolicy.fold))
    }

    static func album(id: String, title: String, artists: [String]) -> Self {
        Self(type: .album, id: id, title: SearchPolicy.fold(title), artistNames: artists.map(SearchPolicy.fold))
    }

    static func artist(id: String, name: String) -> Self {
        let folded = SearchPolicy.fold(name)
        return Self(type: .artist, id: id, title: folded, name: folded)
    }

    static func playlist(id: String, name: String, description: String) -> Self {
        Self(type: .playlist, id: id, title: SearchPolicy.fold(name), description: SearchPolicy.fold(description))
    }

    static func composer(id: String, name: String) -> Self {
        Self(type: .composer, id: id, title: SearchPolicy.fold(name))
    }
}

/// A parsed user query. Desktop `bleve.go` Search: fold diacritics, drop `*`, split on whitespace,
/// require every term (exact or prefix), and rank the exact multi-term phrase higher.
nonisolated struct SearchQuery: Sendable, Equatable {
    /// Desktop `searchRequest.Size`.
    static let limit = 200

    /// Per whitespace-separated term, its index tokens in order.
    let terms: [[String]]

    init(_ text: String) {
        terms = SearchPolicy.fold(text).replacingOccurrences(of: "*", with: "")
            .split(whereSeparator: \.isWhitespace)
            .map { SearchPolicy.tokens(String($0)) }
            .filter { !$0.isEmpty }
    }

    var isEmpty: Bool { terms.isEmpty }

    /// Every term must match. A term matches a token prefix; a term made of several tokens
    /// (for example `ac/dc`) matches those tokens adjacently with the last one as a prefix.
    var expression: String {
        terms.map { "\"\($0.joined(separator: " "))\"*" }.joined(separator: " ")
    }

    /// The exact phrase boosted by desktop when the query has more than one term.
    var phraseExpression: String? {
        terms.count > 1 ? "\"\(terms.flatMap { $0 }.joined(separator: " "))\"" : nil
    }
}

nonisolated enum SearchPolicy {
    /// Desktop `domain.FoldUnicode` followed by the analyzer's lowercase filter.
    static func fold(_ text: String) -> String {
        LibraryPolicy.fold(text).lowercased()
    }

    /// Splits text the way the index tokenizer does: runs of letters, marks and digits.
    /// Only these characters reach an index expression, so user input cannot inject syntax.
    static func tokens(_ text: String) -> [String] {
        text.unicodeScalars.split { !CharacterSet.alphanumerics.contains($0) }
            .map { String(String.UnicodeScalarView($0)) }
    }
}
