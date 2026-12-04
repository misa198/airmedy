import Foundation

struct LibrarySearchResults: Sendable {
    var tracks: [LibraryTrack] = []
    var albums: [LibraryAlbum] = []
    var artists: [LibraryEntity] = []
    var playlists: [LibraryPlaylist] = []
    var composers: [LibraryEntity] = []

    var isEmpty: Bool {
        tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty && composers.isEmpty
    }

    @concurrent func matching(_ query: String, favoritesName: String) async throws -> Self {
        let phrase = LibraryText.normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let terms = Self.words(in: phrase)
        guard !terms.isEmpty else { return Self() }

        func matches<Item: Identifiable>(_ items: [Item], sortName: (Item) -> String,
                                         fields: (Item) -> [String]) throws -> [Item] where Item.ID == String {
            let ranked = try items.compactMap { item -> (item: Item, rank: Int, name: LibraryText.AlphabeticalKey)? in
                try Task.checkCancellation()
                let text = fields(item).map(LibraryText.normalized)
                let words = text.flatMap(Self.words)
                guard terms.allSatisfy({ term in words.contains { $0.hasPrefix(term) } }) else { return nil }
                let rank = text.contains(phrase) ? 0 : (text.contains { $0.hasPrefix(phrase) } ? 1 : 2)
                return (item, rank, LibraryText.AlphabeticalKey(sortName(item)))
            }
            return ranked.sorted { ($0.rank, $0.name, $0.item.id) < ($1.rank, $1.name, $1.item.id) }.map(\.item)
        }

        let results = try Self(
            tracks: matches(tracks, sortName: \.sortTitle) { [$0.title, $0.artists] + $0.searchMetadata },
            albums: matches(albums, sortName: \.sortTitle) { [$0.title, $0.artist] },
            artists: matches(artists, sortName: \.nameForSorting) { [$0.name] },
            playlists: matches(playlists, sortName: { $0.isFavorites ? favoritesName : $0.name }) {
                [$0.isFavorites ? favoritesName : $0.name, $0.searchDescription]
            },
            composers: matches(composers, sortName: \.nameForSorting) { [$0.name] }
        )
        try Task.checkCancellation()
        return results
    }

    private static func words(in text: String) -> [Substring] {
        text.split { !$0.isLetter && !$0.isNumber }
    }
}
