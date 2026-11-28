nonisolated struct M3U8Playlist: Sendable {
    struct Entry: Sendable, Equatable {
        var path = ""
        var title = ""
        var artist = ""
    }

    var name = ""
    var entries: [Entry] = []
}
