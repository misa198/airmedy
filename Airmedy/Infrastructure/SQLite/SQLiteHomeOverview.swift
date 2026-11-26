extension SQLiteStore {
    func homeOverview() throws -> HomeOverview {
        let db = try database()
        // These three clauses are fixed desktop rankings. Track hydration keeps that order.
        func tracks(_ ranking: String) throws -> [Track] {
            try Task.checkCancellation()
            let ids = try db.rows("SELECT id FROM tracks \(ranking) LIMIT 28").map { $0["id"]!.string }
            return try playbackTracks(ids: ids)
        }

        return try HomeOverview(
            recentlyPlayed: tracks("WHERE play_count > 0 ORDER BY updated_at DESC, id"),
            mostListened: tracks("WHERE play_count > 0 ORDER BY play_count DESC, id"),
            leastListened: tracks("ORDER BY play_count, updated_at, id")
        )
    }
}
