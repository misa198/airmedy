nonisolated enum MoodRadio {
    static let candidateLimit = 80
    static let batchSize = 15
    static let refillThreshold = 3

    static func select(from ranked: [Track], random: () -> Double = { Double.random(in: 0..<1) }) -> [Track] {
        var candidates = ranked
        var selected: [Track] = []
        var usedAlbums = Set<String>()
        var recentArtists: [String] = []

        while selected.count < batchSize && !candidates.isEmpty {
            let window = candidates.prefix(selected.count < 3 ? 20 : candidates.count)
            let otherArtists = window.indices.filter { rank in
                guard let artist = candidates[rank].artists.first?.id else { return true }
                return !recentArtists.contains(artist)
            }
            let otherAlbums = otherArtists.filter { rank in
                guard let album = candidates[rank].albumID else { return true }
                return !usedAlbums.contains(album)
            }
            let eligible = !otherAlbums.isEmpty ? otherAlbums : (!otherArtists.isEmpty ? otherArtists : Array(window.indices))
            let weights = eligible.map { 1 / Double($0 + 1).squareRoot() }
            var target = random() * weights.reduce(0, +)
            var chosen = eligible[eligible.count - 1]
            for (rank, weight) in zip(eligible, weights) {
                target -= weight
                if target <= 0 {
                    chosen = rank
                    break
                }
            }

            let track = candidates.remove(at: chosen)
            selected.append(track)
            if let album = track.albumID, !album.isEmpty { usedAlbums.insert(album) }
            if let artist = track.artists.first?.id, !artist.isEmpty {
                recentArtists.append(artist)
                if recentArtists.count > 3 { recentArtists.removeFirst() }
            }
        }
        return selected
    }
}
