import XCTest
import SwiftUI
@testable import Airmedy

private struct PlaylistImportExtractor: MetadataExtractor {
    func extract(_ file: ScanFile) async throws -> MetadataRead {
        if file.path.hasSuffix("/corrupt.flac") { throw CocoaError(.fileReadCorruptFile) }
        var track = Track()
        track.path = file.path
        track.fileSize = file.size
        track.mtime = file.mtime
        if file.path.hasSuffix("/tagged.flac") {
            track.title = "Tagged title"
            track.rawArtistNames = "Tagged artist"
        }
        return MetadataRead(track: track, album: Album())
    }
}

final class PlaylistTests: XCTestCase {
    func testM3U8ExportWritesOrderedUTF8MetadataAndSmartResults() async throws {
        let (store, db) = try await makeStore(tracks: ["a", "b"])
        try db.run("""
            INSERT INTO albums (id, title, sort_title, normalization_key, created_at, updated_at)
                VALUES ('album', 'Đêm', 'đêm', 'đêm', 'x', 'x')
            """)
        try db.run("""
            UPDATE tracks SET title='Bản nhạc', raw_artist_names='Ca sĩ; Khách',
                raw_genre_names='Jazz; Pop', duration=67, album_id='album', is_favorite=1
            WHERE id='b'
            """)
        let service = PlaylistService(repository: store, artwork: NoArtwork(), palette: NoPalette(),
                                      files: NativePlaylistFiles())
        let playlist = try await service.create(name: "Buổi\ntối", trackIDs: ["b", "a"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Export.m3u8")
        let header = "#EXTM3U\n#EXTENC:UTF-8\n"
        let taggedTrack = """
            #EXTINF:67,Ca sĩ; Khách - Bản nhạc
            #EXTALB:Đêm
            #EXTART:Ca sĩ; Khách
            #EXTGENRE:Jazz
            /Music/b.mp3

            """
        try await service.exportM3U8(id: playlist.id, to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                       header + "#PLAYLIST:Buổi tối\n" + taggedTrack + "#EXTINF:0,a\n/Music/a.mp3\n")
        let preview = try await service.previewImport(file: url)
        XCTAssertEqual(preview.entries.map(\.path), ["/Music/b.mp3", "/Music/a.mp3"])

        let rule = SmartRule(field: .isFavorite, op: .is, value: .bool(true))
        for liveUpdating in [true, false] {
            let smart = try await service.createSmart(name: "Smart", config: SmartPlaylistConfig(
                root: SmartRuleGroup(rules: [rule]), liveUpdating: liveUpdating))
            try await service.exportM3U8(id: smart.id, to: url)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), header + "#PLAYLIST:Smart\n" + taggedTrack)
        }
        await store.close()
    }

    func testM3U8ExportPreservesDestinationOnFailureOrCancellation() async throws {
        let (store, db) = try await makeStore(tracks: ["corrupt"])
        try db.run("UPDATE tracks SET path='/Music/bad' || char(10) || '/other.mp3' WHERE id='corrupt'")
        let service = PlaylistService(repository: store, artwork: NoArtwork(), palette: NoPalette(),
                                      files: NativePlaylistFiles())
        let playlist = try await service.create(name: "Invalid", trackIDs: ["corrupt"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m3u8")
        let original = Data("Existing file".utf8)
        try original.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            try await service.exportM3U8(id: playlist.id, to: url)
            XCTFail("Expected an unrepresentable track path to fail")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteInvalidFileName)
        }
        for (id, expected) in [("missing", PlaylistError.notFound), (Playlist.favoritesID, .systemPlaylist)] {
            do {
                try await service.exportM3U8(id: id, to: url)
                XCTFail("Expected playlist lookup to fail")
            } catch { XCTAssertEqual(error as? PlaylistError, expected) }
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await service.exportM3U8(id: playlist.id, to: url)
        }
        do {
            try await cancelled.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: url), original)
        await store.close()
    }

    func testM3U8ImportPreservesOrderAndValidatesWatchedFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let music = directory.appendingPathComponent("Music")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = NativeLibraryFiles()
        let folder = try await files.select(music)
        let outside = directory.appendingPathComponent("outside.flac")
        for path in ["tagged.flac", "untagged.flac", "corrupt.flac", "text.txt"] {
            try Data([0]).write(to: music.appendingPathComponent(path))
        }
        try Data([0]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: music.appendingPathComponent("escape.flac"), withDestinationURL: outside)

        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("library.sqlite"))
        try await store.addFolder(folder, replacing: [])
        let artwork = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let library = LibraryService(repository: store, files: files, extractor: PlaylistImportExtractor(),
                                     artwork: artwork, identity: MD5LibraryIdentity())
        let playlists = PlaylistService(repository: store, artwork: NoArtwork(), palette: NoPalette(),
                                        files: NativePlaylistFiles())
        let playlistFile = directory.appendingPathComponent("list.m3u8")
        let root = folder.path
        let lines = [
            "\u{FEFF}#EXTM3U", "#PLAYLIST:Écoute", "#EXTART:Fallback artist",
            "#EXTINF:120,Ignored artist - Fallback title", "#EXTALB:Ignored album",
            "\(root)/untagged.flac", "#EXTINF:0,Ignored artist - Ignored title", "\(root)/tagged.flac",
            "\(root)/untagged.flac", "\(root)/missing.flac", "\(root)/escape.flac",
            "\(root)/corrupt.flac", "\(root)/text.txt", "untagged.flac",
            "https://example.org/track.flac", "\(root)/../outside.flac",
        ]
        try Data(lines.joined(separator: "\r\n").utf8).write(to: playlistFile)
        let preview = try await playlists.previewImport(file: playlistFile)
        XCTAssertEqual(preview.name, "Écoute")
        XCTAssertEqual(preview.entries.count, 10)
        XCTAssertEqual(preview.entries.first?.artist, "Fallback artist")
        XCTAssertEqual(preview.entries.dropFirst(2).first?.title, "")

        // The confirmation uses the selected preview even if the source file has since changed.
        try Data("invalid".utf8).write(to: playlistFile)
        let imported = try await playlists.importM3U8(preview, name: "Renamed", library: library)
        let tracks = try await playlists.tracks(id: imported.id)
        XCTAssertEqual(imported.name, "Renamed")
        XCTAssertEqual(tracks.map(\.title), ["Fallback title", "Tagged title"])
        XCTAssertEqual(tracks.map(\.rawArtistNames), ["Fallback artist", "Tagged artist"])
        let snapshot = await library.currentSnapshot()
        XCTAssertEqual(snapshot.count, 2)

        let repeatImport = try await playlists.importM3U8(
            .init(entries: [.init(path: "\(root)/untagged.flac", title: "Replacement")]),
            name: "Repeat", library: library)
        let existing = try await playlists.tracks(id: repeatImport.id)
        XCTAssertEqual(existing.map(\.title), ["Fallback title"])
        let empty = try await playlists.importM3U8(.init(entries: [.init(path: "relative.flac")]),
                                                  name: "Empty", library: library)
        let emptyTracks = try await playlists.tracks(id: empty.id)
        XCTAssertTrue(emptyTracks.isEmpty)
        await library.shutdown()
        await store.close()
    }

    func testM3U8RejectsMissingHeaderAndCancellationDoesNotCreatePlaylist() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let playlistFile = directory.appendingPathComponent("list.m3u")
        try Data("#EXTINF:0,Title\n/song.flac".utf8).write(to: playlistFile)
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("library.sqlite"))
        let library = LibraryService(repository: store, files: NativeLibraryFiles(), extractor: PlaylistImportExtractor(),
                                     artwork: DiskArtworkCache(directory: directory), identity: MD5LibraryIdentity())
        let playlists = PlaylistService(repository: store, artwork: NoArtwork(), palette: NoPalette(),
                                        files: NativePlaylistFiles())
        do {
            _ = try await playlists.previewImport(file: playlistFile)
            XCTFail("Expected a missing-header failure")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadCorruptFile)
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await playlists.importM3U8(.init(), name: "Cancelled", library: library)
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let saved = try await playlists.playlists()
        XCTAssertTrue(saved.allSatisfy(\.isFavorites))
        await library.shutdown()
        await store.close()
    }

    func testPinnedSidebarDragClampsAndSlidesOnlyCrossedRows() {
        var drag = VerticalReorderDrag(ids: ["a", "b", "c", "d"], source: 1, stride: 38, translation: 18)
        XCTAssertEqual(drag.offset, 18)
        XCTAssertEqual(drag.destination, 1)
        XCTAssertEqual(drag.neighborOffset(at: 2), 0)

        drag.translation = 20
        XCTAssertEqual(drag.destination, 2)
        XCTAssertEqual(drag.neighborOffset(at: 2), -38)
        XCTAssertEqual(drag.neighborOffset(at: 3), 0)

        drag.translation = 400
        XCTAssertEqual(drag.destination, 3)
        XCTAssertEqual(drag.offset, 76)
        XCTAssertEqual(drag.neighborOffset(at: 3), -38)

        drag.translation = -400
        XCTAssertEqual(drag.destination, 0)
        XCTAssertEqual(drag.offset, -38)
        XCTAssertEqual(drag.neighborOffset(at: 0), 38)
        XCTAssertEqual(drag.neighborOffset(at: 1), 0)
    }

    func testPinnedSidebarOrderMovesFavoritesAndPreservesNewPins() throws {
        let date = Date(timeIntervalSince1970: 0)
        let favorites = Playlist(id: Playlist.favoritesID, name: "Favorites", createdAt: date, updatedAt: date)
        let first = Playlist(id: "first", name: "First", pinnedAt: date, createdAt: date, updatedAt: date)
        let second = Playlist(id: "second", name: "Second", pinnedAt: date, createdAt: date, updatedAt: date)
        let newPin = Playlist(id: "new", name: "New", pinnedAt: date, createdAt: date, updatedAt: date)
        let pins = [favorites, first, second]

        XCTAssertEqual(PinnedPlaylistOrder.apply(Data(), to: pins), pins)
        let saved = try XCTUnwrap(PinnedPlaylistOrder.moving(second.id, to: favorites.id, in: pins))
        let reordered = PinnedPlaylistOrder.apply(saved, to: pins)
        XCTAssertEqual(reordered, [second, favorites, first])
        let movedDown = try XCTUnwrap(PinnedPlaylistOrder.moving(second.id, to: first.id, in: reordered))
        XCTAssertEqual(PinnedPlaylistOrder.apply(movedDown, to: pins), [favorites, first, second])
        XCTAssertEqual(PinnedPlaylistOrder.apply(saved, to: [favorites, second, newPin]), [second, favorites, newPin])
        XCTAssertNil(PinnedPlaylistOrder.moving(first.id, to: "allPlaylists", in: pins))
        XCTAssertNil(PinnedPlaylistOrder.moving("missing", to: favorites.id, in: pins))
    }

    func testBrowserFiltersLocalizedFavoritesAndOrdersDuplicateNamesByID() async {
        let date = Date(timeIntervalSince1970: 0)
        let favorites = Playlist(id: Playlist.favoritesID, name: "Favorites", createdAt: date, updatedAt: date)
        let first = Playlist(id: "a", name: "Điện", createdAt: date, updatedAt: date)
        let second = Playlist(id: "b", name: "Điện", createdAt: date, updatedAt: date)
        let items = [second, first, favorites]
        let locale = Locale(identifier: "vi")

        let all = await PlaylistBrowserFilter.apply(items, query: "", locale: locale)
        XCTAssertEqual(all.map(\.id), [favorites.id, first.id, second.id])
        let matches = await PlaylistBrowserFilter.apply(items, query: "dien", locale: locale)
        XCTAssertEqual(matches.map(\.id), [first.id, second.id])
        XCTAssertEqual(favorites.displayName(locale: locale), "Yêu thích")
        XCTAssertEqual(favorites.displayName(locale: Locale(identifier: "fr")), "Favoris")
        let localizedFavorites = await PlaylistBrowserFilter.apply(items, query: "yeu thich", locale: locale)
        XCTAssertEqual(localizedFavorites.map(\.id), [favorites.id])
    }

    func testBrowserCoverRefreshTargetsOnlyFavoriteDependentFallbacks() {
        let date = Date(timeIntervalSince1970: 0)
        let normal = Playlist(id: "normal", name: "Normal", createdAt: date, updatedAt: date)
        var favorites = Playlist(id: Playlist.favoritesID, name: "Favorites", createdAt: date, updatedAt: date)
        let favoriteRule = SmartRule(field: .isFavorite, op: .is, value: .bool(true))
        var live = Playlist(id: "live", name: "Live", isSmart: true,
                            smartConfig: SmartPlaylistConfig(root: SmartRuleGroup(rules: [favoriteRule]), liveUpdating: true),
                            createdAt: date, updatedAt: date)
        func invalidated(_ playlist: Playlist) -> Bool {
            PlaylistCoverRequest(playlist: playlist, libraryRevision: 1, favoritesRevision: 0, membershipRevision: 0)
                != PlaylistCoverRequest(playlist: playlist, libraryRevision: 1, favoritesRevision: 1, membershipRevision: 0)
        }

        XCTAssertFalse(invalidated(normal))
        XCTAssertTrue(invalidated(favorites))
        XCTAssertTrue(invalidated(live))
        favorites.artworkKey = "custom"
        XCTAssertFalse(invalidated(favorites))
        live.artworkKey = "custom"
        XCTAssertFalse(invalidated(live))
        live.artworkKey = nil
        live.smartConfig?.liveUpdating = false
        XCTAssertFalse(invalidated(live))
    }

    func testPlaylistCoverUsesOnlyFirstFourTracks() {
        let tracks = ["", "a", "a", "b", "c", "d"].enumerated().map { index, key in
            Track(id: "\(index)", artworkKey: key)
        }
        XCTAssertEqual(PlaylistCoverRequest.fallbackKeys(in: tracks), ["a"])
        XCTAssertEqual(PlaylistCoverRequest.fallbackKeys(in: Array(tracks.suffix(4))), ["a", "b", "c", "d"])
        XCTAssertEqual(PlaylistCoverRequest.fallbackKeys(in: []), [])
    }

    // MARK: LexoRank (lexorank-go v1.0.2 lexorank_test.go)

    func testLexoRankMatchesDesktopVectors() throws {
        XCTAssertEqual(LexoRank.min.description, "0|000000:")
        XCTAssertEqual(LexoRank.max.description, "0|zzzzzz:")
        XCTAssertEqual(LexoRank.middle.description, "0|hzzzzz:")
        XCTAssertEqual(try LexoRank.min.between(LexoRank.min.next()).description, "0|0i0000:")
        let previous = LexoRank.max.previous()
        let between = try LexoRank.max.between(previous)
        XCTAssertEqual(between.description, "0|yzzzzz:")
        XCTAssertTrue(previous.description < between.description && between.description < LexoRank.max.description)
        for (prevStep, nextStep, expected) in [(0, 1, "0|0i0000:"), (1, 0, "0|0i0000:"), (3, 5, "0|10000o:"), (5, 3, "0|10000o:"),
                                               (15, 30, "0|10004s:"), (31, 32, "0|10006s:"), (100, 200, "0|1000x4:"), (200, 100, "0|1000x4:")] {
            var left = LexoRank.min, right = LexoRank.min
            for _ in 0..<prevStep { left = left.next() }
            for _ in 0..<nextStep { right = right.next() }
            XCTAssertEqual(try left.between(right).description, expected, "\(prevStep), \(nextStep)")
        }
        XCTAssertNil(LexoRank("badformat"))
        XCTAssertNil(LexoRank("9|000000:"))
        XCTAssertNil(LexoRank("0|00:00:"))
        XCTAssertEqual(LexoRank("0|hzzzzz:"), .middle)
        XCTAssertThrowsError(try LexoRank.min.between(.min)) { XCTAssertEqual($0 as? PlaylistError, .invalidRank) }
        XCTAssertThrowsError(try LexoRank.min.between(LexoRank.min.inNextBucket()))
    }

    func testOrderingAppendsMovesAndKeepsLexicalOrder() throws {
        let ranks = try PlaylistOrdering.appended(after: nil, count: 3)
        XCTAssertEqual(ranks.first, "0|hzzzzz:")
        XCTAssertEqual(ranks, ranks.sorted())
        XCTAssertEqual(Set(ranks).count, 3)
        let more = try PlaylistOrdering.appended(after: ranks.last, count: 2)
        XCTAssertTrue(ranks.last! < more[0] && more[0] < more[1])
        XCTAssertThrowsError(try PlaylistOrdering.appended(after: "garbage", count: 1))
        XCTAssertEqual(try PlaylistOrdering.position(after: nil, before: nil), LexoRank.middle.description)
        let first = try PlaylistOrdering.position(after: nil, before: ranks[0])
        XCTAssertLessThan(first, ranks[0])
        let middle = try PlaylistOrdering.position(after: ranks[0], before: ranks[1])
        XCTAssertTrue(ranks[0] < middle && middle < ranks[1])
        // Repeatedly inserting into the same gap eventually needs a rebalance.
        var low = ranks[0], high = ranks[1], rebalance = false
        for _ in 0..<40 where !rebalance {
            high = try PlaylistOrdering.position(after: low, before: high)
            XCTAssertTrue(low < high)
            rebalance = PlaylistOrdering.needsRebalance(high)
        }
        XCTAssertTrue(rebalance)
        XCTAssertEqual(PlaylistOrdering.rebalanced(count: 3), ranks)
    }

    // MARK: Smart rules (smart_rules_test.go)

    func testSmartConfigDecodesDesktopJSONAndValidates() throws {
        let json = """
            {"root":{"match":"any","rules":[],"groups":[
              {"match":"all","groups":[],"rules":[{"field":"genre","op":"is","value":"Rock"},{"field":"year","op":"between","value":[1990,1999]}]},
              {"match":"","rules":[{"field":"bpm","op":"lt","value":"100"},{"field":"is_favorite","op":"is","value":true}]}]},
             "limit":{"enabled":true,"count":25,"by":"most_played"},"live_updating":true}
            """
        let config = try JSONDecoder().decode(SmartPlaylistConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.root.groups[1].match, .all)
        XCTAssertEqual(config.limit, SmartPlaylistLimit(enabled: true, count: 25, by: .mostPlayed))
        XCTAssertEqual(config.root.ruleCount, 4)
        XCTAssertTrue(config.dependsOnFavorites)
        XCTAssertNoThrow(try config.validate())
        XCTAssertEqual(try config.root.groups[1].rules[0].operand(), .number(100))
        let roundTrip = try JSONDecoder().decode(SmartPlaylistConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(roundTrip, config)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
        XCTAssertEqual(encoded["live_updating"] as? Bool, true)
        XCTAssertNotNil((encoded["root"] as? [String: Any])?["rules"], "frontend expects both keys on every node")

        for invalid in [#"{"root":{"match":"xor","rules":[]}}"#,
                        #"{"root":{"rules":[{"field":"path; DROP TABLE tracks;--","op":"is","value":"x"}]}}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(SmartPlaylistConfig.self, from: Data(invalid.utf8)))
        }
        func rule(_ field: SmartRuleField, _ op: SmartRuleOperator, _ value: SmartRuleValue) -> SmartPlaylistConfig {
            SmartPlaylistConfig(root: SmartRuleGroup(rules: [SmartRule(field: field, op: op, value: value)]))
        }
        for invalid in [rule(.year, .is, .number(2000)), rule(.year, .gt, .text("not-a-number")),
                        rule(.year, .between, .list([.number(1)])), rule(.genre, .is, .number(1)),
                        rule(.isFavorite, .is, .number(1)), rule(.bpm, .gt, .number(.infinity))] {
            XCTAssertThrowsError(try invalid.validate()) { XCTAssertEqual($0 as? PlaylistError, .invalidRule) }
        }
        XCTAssertThrowsError(try SmartPlaylistConfig().validate()) { XCTAssertEqual($0 as? PlaylistError, .noRules) }
        let many = SmartPlaylistConfig(root: SmartRuleGroup(rules: Array(repeating: SmartRule(field: .bpm, op: .gt, value: .number(1)), count: 17)))
        XCTAssertThrowsError(try many.validate()) { XCTAssertEqual($0 as? PlaylistError, .tooManyRules) }
        var limited = rule(.bpm, .gt, .number(1))
        limited.limit = SmartPlaylistLimit(enabled: true, count: 0, by: .title)
        XCTAssertThrowsError(try limited.validate()) { XCTAssertEqual($0 as? PlaylistError, .invalidLimit) }
        XCTAssertFalse(rule(.isFavorite, .is, .bool(true)).dependsOnFavorites, "frozen snapshots do not follow favorites")
    }

    func testEffectiveLimitAndOrder() {
        var config = SmartPlaylistConfig()
        XCTAssertNil(config.effectiveLimit(cap: nil))
        XCTAssertEqual(config.effectiveLimit(cap: 4), 4)
        XCTAssertEqual(config.order, .title)
        config.limit = SmartPlaylistLimit(enabled: true, count: 25, by: .random)
        XCTAssertEqual(config.effectiveLimit(cap: nil), 25)
        XCTAssertEqual(config.effectiveLimit(cap: 4), 4)
        config.limit.count = 2
        XCTAssertEqual(config.effectiveLimit(cap: 4), 2)
        XCTAssertEqual(config.order, .random)
    }

    func testWhereClauseMatchesDesktopTranslation() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func compile(_ group: SmartRuleGroup) throws -> (String, [SQLiteValue]) { try SQLiteSmartRules.whereClause(group, now: now) }
        XCTAssertEqual(try compile(SmartRuleGroup()).0, "1=1")
        let (columns, columnArgs) = try compile(SmartRuleGroup(rules: [
            SmartRule(field: .year, op: .between, value: .list([.number(1990), .number(1999)])),
            SmartRule(field: .isFavorite, op: .is, value: .bool(true)),
            SmartRule(field: .bitrate, op: .gte, value: .number(320)),
        ]))
        XCTAssertEqual(columns, "(CAST(substr(t.release_date,1,4) AS INTEGER) BETWEEN ? AND ? AND t.is_favorite = ? AND t.bitrate >= ?)")
        XCTAssertEqual(columnArgs, [.real(1990), .real(1999), .integer(1), .real(320)])
        let (mood, moodArgs) = try compile(SmartRuleGroup(match: .any, rules: [
            SmartRule(field: .energy, op: .between, value: .list([.number(0.6), .number(1)])),
            SmartRule(field: .danceability, op: .gte, value: .number(0.5)),
            SmartRule(field: .brightness, op: .lt, value: .number(0.8)),
        ]))
        XCTAssertEqual(mood, "(tf.energy BETWEEN ? AND ? OR tf.danceability >= ? OR tf.brightness < ?)")
        XCTAssertEqual(moodArgs.count, 4)
        let (genre, genreArgs) = try compile(SmartRuleGroup(rules: [SmartRule(field: .genre, op: .contains, value: .text("Ro"))]))
        XCTAssertEqual(genre, "(EXISTS (SELECT 1 FROM track_genres j JOIN genres n ON j.genre_id = n.id WHERE j.track_id = t.id AND n.name LIKE ?))")
        XCTAssertEqual(genreArgs, [.text("%Ro%")])
        let (artist, _) = try compile(SmartRuleGroup(rules: [SmartRule(field: .artist, op: .isNot, value: .text("A"))]))
        XCTAssertTrue(artist.hasPrefix("(NOT EXISTS (SELECT 1 FROM track_artists j JOIN artists n ON j.artist_id = n.id"))
        let (added, addedArgs) = try compile(SmartRuleGroup(rules: [SmartRule(field: .addedAt, op: .inLastDays, value: .number(30))]))
        XCTAssertEqual(added, "(t.created_at >= ?)", "sargable: no function around the column")
        XCTAssertEqual(addedArgs, [.text(SQLiteStore.timestamp(now.addingTimeInterval(-30 * 86_400)))])
        let rock = SmartRuleGroup(rules: [SmartRule(field: .genre, op: .is, value: .text("Rock")),
                                          SmartRule(field: .year, op: .between, value: .list([.number(1990), .number(1999)]))])
        let jazz = SmartRuleGroup(rules: [SmartRule(field: .genre, op: .is, value: .text("Jazz")),
                                          SmartRule(field: .bpm, op: .lt, value: .number(100))])
        let (nested, nestedArgs) = try compile(SmartRuleGroup(match: .any, groups: [rock, jazz]))
        XCTAssertTrue(nested.hasPrefix("(("))
        XCTAssertEqual(nested.components(separatedBy: ") OR (").count, 2)
        XCTAssertEqual(nestedArgs.count, 5)
        XCTAssertThrowsError(try compile(SmartRuleGroup(groups: [SmartRuleGroup(rules: [SmartRule(field: .year, op: .is, value: .number(1))])])))
        XCTAssertEqual(SQLiteSmartRules.orderBy(.title), "t.sort_title")
        XCTAssertEqual(SQLiteSmartRules.orderBy(.random), "RANDOM()")
        XCTAssertEqual(SQLiteSmartRules.orderBy(.album), "a.title, t.disc_number, t.track_number")
        XCTAssertEqual(SQLiteSmartRules.orderBy(.mostPlayed), "t.play_count DESC")
    }

    // MARK: Storage (playlist_repository_test.go)

    func testCreatePlaylistWithTracksPreservesOrderAndRollsBackOnFailure() async throws {
        let (store, db) = try await makeStore(tracks: ["t1", "t2"])
        let service = PlaylistService(repository: store, artwork: NoArtwork(), palette: NoPalette(), files: NativePlaylistFiles())

        let playlist = try await service.create(name: "Selected Tracks", trackIDs: ["t2", "t1", "t2"])
        let tracks = try await service.tracks(id: playlist.id)
        XCTAssertEqual(tracks.map(\.id), ["t2", "t1"])

        do {
            _ = try await service.create(name: "Incomplete", trackIDs: ["t1", "missing"])
            XCTFail("Expected creation to fail when a selected track is missing")
        } catch {
            XCTAssertEqual(try db.integers("SELECT count(*) FROM playlists WHERE name='Incomplete'"), [0])
            XCTAssertEqual(try db.integers("SELECT count(*) FROM playlist_tracks"), [2])
        }

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.create(name: "Cancelled", trackIDs: ["t1"])
        }
        do {
            _ = try await cancelled.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertEqual(try db.integers("SELECT count(*) FROM playlists WHERE name='Cancelled'"), [0])
        }
        await store.close()
    }

    func testStoredMembershipOrderMovesAndCascades() async throws {
        let (store, db) = try await makeStore(tracks: ["t1", "t2", "t3", "t4", "t5"])
        let playlist = Playlist(id: "pl", name: "Mix", createdAt: Date(), updatedAt: Date())
        try await store.createPlaylist(playlist)
        try await store.appendTracks(playlistID: "pl", trackIDs: ["t1"])
        try await store.appendTracks(playlistID: "pl", trackIDs: ["t2", "t3", "t1", "t4", "t2"])
        let positions = try db.rows("SELECT position FROM playlist_tracks WHERE playlist_id='pl' ORDER BY position").map { $0["position"]!.string }
        XCTAssertEqual(positions.count, 4)
        XCTAssertEqual(Set(positions).count, 4, "no duplicate positions")
        let value1 = try await store.playlistTracks(id: "pl", limit: nil).map(\.id)
        XCTAssertEqual(value1, ["t1", "t2", "t3", "t4"])
        let value2 = try await store.playlistTracks(id: "pl", limit: 2).map(\.id)
        XCTAssertEqual(value2, ["t1", "t2"])
        let value3 = try await store.playlistTracks(id: "pl", limit: nil).first?.artists.map(\.name)
        XCTAssertEqual(value3, ["Artist t1"])

        try await store.moveTrack(playlistID: "pl", trackID: "t4", after: nil, before: "t1")
        try await store.moveTrack(playlistID: "pl", trackID: "t1", after: "t2", before: "t3")
        try await store.moveTrack(playlistID: "pl", trackID: "t2", after: "t3", before: nil)
        let value4 = try await store.playlistTracks(id: "pl", limit: nil).map(\.id)
        XCTAssertEqual(value4, ["t4", "t1", "t3", "t2"])
        do {
            try await store.moveTrack(playlistID: "pl", trackID: "t5", after: nil, before: nil)
            XCTFail("expected missing track")
        } catch { XCTAssertEqual(error as? PlaylistError, .missingTrack) }

        // Squeeze the gap after t4 until a rank grows long enough to rebalance; order must survive.
        for _ in 0..<40 {
            try await store.moveTrack(playlistID: "pl", trackID: "t2", after: "t4", before: "t1")
            try await store.moveTrack(playlistID: "pl", trackID: "t1", after: "t4", before: "t2")
        }
        let value5 = try await store.playlistTracks(id: "pl", limit: nil).map(\.id)
        XCTAssertEqual(value5, ["t4", "t1", "t2", "t3"])
        XCTAssertEqual(try db.rows("SELECT position FROM playlist_tracks WHERE track_id='t4'").first?["position"],
                       .text(LexoRank.middle.description), "rebalanced from the middle rank")
        let longest = try db.rows("SELECT max(length(position)) AS n FROM playlist_tracks WHERE playlist_id='pl'").first!["n"]!.integer
        XCTAssertLessThanOrEqual(longest, Int64(PlaylistOrdering.maxRankLength))

        let value6 = try await store.playlistIDs(containing: "t3")
        XCTAssertEqual(value6, ["pl"])
        try await store.removeTracks(playlistID: "pl", trackIDs: ["t3"])
        let value7 = try await store.playlistIDs(containing: "t3")
        XCTAssertEqual(value7, [])
        try db.run("DELETE FROM tracks WHERE id='t4'")
        let value8 = try await store.playlistTracks(id: "pl", limit: nil).map(\.id)
        XCTAssertEqual(value8, ["t1", "t2"])
        try await store.deletePlaylist(id: "pl")
        XCTAssertEqual(try db.integers("SELECT count(*) FROM playlist_tracks"), [0])
        do { try await store.deletePlaylist(id: "pl"); XCTFail("expected not found") }
        catch { XCTAssertEqual(error as? PlaylistError, .notFound) }
        // An unknown track rolls the whole append back.
        try await store.createPlaylist(Playlist(id: "p2", name: "B", createdAt: Date(), updatedAt: Date()))
        do { try await store.appendTracks(playlistID: "p2", trackIDs: ["t1", "missing"]); XCTFail("expected FK failure") } catch {}
        XCTAssertEqual(try db.integers("SELECT count(*) FROM playlist_tracks WHERE playlist_id='p2'"), [0])
        await store.close()
    }

    func testPinArtworkAndFavoritesRow() async throws {
        let (store, _) = try await makeStore(tracks: [])
        let favorites = try await store.playlist(id: Playlist.favoritesID)
        XCTAssertEqual(favorites?.name, "Favorites")
        XCTAssertEqual(favorites?.isSmart, false)
        try await store.createPlaylist(Playlist(id: "pl", name: "Pins", createdAt: Date(), updatedAt: Date()))
        let value9 = try await store.playlist(id: "pl")?.pinnedAt
        XCTAssertNil(value9)
        let value10 = try await store.togglePinned(id: "pl", at: Date())
        XCTAssertTrue(value10)
        let value11 = try await store.playlist(id: "pl")?.pinnedAt
        XCTAssertNotNil(value11)
        let value12 = try await store.togglePinned(id: "pl", at: Date())
        XCTAssertFalse(value12)
        let value13 = try await store.playlist(id: "pl")?.pinnedAt
        XCTAssertNil(value13)
        try await store.setArtwork(id: "pl", key: "abc.jpg", at: Date())
        let value14 = try await store.artworkKeys().contains("abc.jpg")
        XCTAssertTrue(value14, "library artwork cleanup must keep playlist covers")
        try await store.updateDetails(id: "pl", name: "Renamed", description: "d", at: Date())
        let saved = try await store.playlist(id: "pl")
        XCTAssertEqual(saved?.name, "Renamed")
        XCTAssertEqual(saved?.artworkKey, "abc.jpg")
        let value15 = try await store.playlists().map(\.name)
        XCTAssertEqual(value15, ["Favorites", "Renamed"])
        await store.close()
    }

    func testFavoritesCoverImportSurvivesConcurrentCleanupAndFailedReplacement() async throws {
        let (store, _) = try await makeStore(tracks: [])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let service = PlaylistService(repository: store, artwork: cache, palette: NoPalette(), files: NativePlaylistFiles())
        let id = Playlist.favoritesID
        let file = directory.appendingPathComponent("cover.png")
        let red = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
        let blue = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC"
        try XCTUnwrap(Data(base64Encoded: red)).write(to: file)
        try await service.setArtwork(id: id, file: file)
        let initial = try await service.playlist(id: id)

        try XCTUnwrap(Data(base64Encoded: blue)).write(to: file)
        try await cache.cleanup {
            let staleKeys = try await store.artworkKeys()
            try await service.setArtwork(id: id, file: file)
            return staleKeys
        }
        let replaced = try await service.playlist(id: id)
        let key = try XCTUnwrap(replaced.artworkKey)
        XCTAssertNotEqual(initial.artworkKey, key)
        let thumbnail = try await cache.artwork(for: key, size: .medium)
        XCTAssertNotNil(thumbnail)

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await service.setArtwork(id: id, file: file)
        }
        do {
            try await cancelled.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        try Data("invalid image".utf8).write(to: file)
        do {
            try await service.setArtwork(id: id, file: file)
            XCTFail("Expected an invalid cover error")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }
        let retained = try await service.playlist(id: id)
        XCTAssertEqual(retained.artworkKey, key)

        try await service.removeArtwork(id: id)
        let removed = try await service.playlist(id: id)
        XCTAssertNil(removed.artworkKey)
        try await cache.cleanup { try await store.artworkKeys() }
        let released = try await cache.artwork(for: key, size: .medium)
        XCTAssertNil(released)
        await store.close()
    }

    @MainActor
    func testSmartPlaylistFilterDraftValidatesAndPreservesGroups() throws {
        let locale = Locale(identifier: "fr")
        let limit = SmartPlaylistLimit(enabled: true, count: 10, by: .mostPlayed)
        var draft = SmartPlaylistFilterDraft()
        XCTAssertThrowsError(try draft.config(locale: locale, limit: limit, liveUpdating: false)) {
            XCTAssertEqual($0 as? PlaylistError, .noRules)
        }

        var genre = SmartPlaylistFilterDraft.Rule()
        genre.value = " "
        draft.groups = [.init(rules: [genre])]
        XCTAssertThrowsError(try draft.config(locale: locale, limit: limit, liveUpdating: false))
        genre.value = "Jazz"
        var tempo = SmartPlaylistFilterDraft.Rule()
        tempo.selectField(.bpm)
        tempo.selectOperator(.between)
        tempo.value = "120,5"
        tempo.upper = "90"
        draft.match = .any
        draft.groups = [.init(match: .any, rules: [genre, tempo]), .init(), .init(rules: [genre])]
        XCTAssertThrowsError(try draft.config(locale: locale, limit: limit, liveUpdating: false))

        draft.groups[0].rules[1].upper = "140x"
        XCTAssertThrowsError(try draft.config(locale: locale, limit: limit, liveUpdating: false))
        draft.groups[0].rules[1].upper = "140"
        let config = try draft.config(locale: locale, limit: limit, liveUpdating: false)
        XCTAssertEqual(config.root.match, .any)
        XCTAssertEqual(config.root.groups.map(\.match), [.any, .all])
        XCTAssertEqual(try config.root.groups[0].rules[1].operand(), .range(120.5, 140))
        XCTAssertEqual(config.limit, limit)
        XCTAssertFalse(config.liveUpdating)
        let restored = try XCTUnwrap(SmartPlaylistFilterDraft(root: config.root, locale: locale))
        XCTAssertEqual(restored.groups[0].rules[1].value, "120,5")
        XCTAssertEqual(try restored.config(locale: locale, limit: limit, liveUpdating: false), config)
        let legacy = try XCTUnwrap(SmartPlaylistFilterDraft(root: .init(match: .any, rules: [config.root.groups[0].rules[0]]),
                                                            locale: locale))
        XCTAssertEqual(legacy.groups[0].match, .any)
        XCTAssertEqual(legacy.groups[0].rules[0].value, "Jazz")
        XCTAssertNil(SmartPlaylistFilterDraft(root: .init(groups: [.init(groups: config.root.groups)]), locale: locale))
        XCTAssertNil(SmartPlaylistNumberInput.parse("12x", locale: locale))
        XCTAssertNil(SmartPlaylistNumberInput.limitCount("1,5", locale: locale))
        XCTAssertEqual(SmartPlaylistNumberInput.limitCount("", locale: locale), 1)
        XCTAssertEqual(SmartPlaylistNumberInput.limitCount("-2", locale: locale), 1)
        XCTAssertEqual(SmartPlaylistNumberInput.limitCount("25", locale: locale), 25)

        tempo.value = ""
        tempo.upper = ""
        draft.groups = [.init(rules: [tempo])]
        let zeroRange = try draft.config(locale: locale, limit: limit, liveUpdating: true)
        XCTAssertEqual(try zeroRange.root.groups[0].rules[0].operand(), .range(0, 0))
        tempo.selectOperator(.gt)
        XCTAssertEqual(try tempo.rule(locale: locale).operand(), .number(0))

        draft.groups = [.init(rules: Array(repeating: genre, count: 17))]
        XCTAssertThrowsError(try draft.config(locale: locale, limit: limit, liveUpdating: false)) {
            XCTAssertEqual($0 as? PlaylistError, .tooManyRules)
        }
    }

    func testMoodPlaylistSelectionProducesOnlyConstrainedRules() throws {
        var selection = MoodPlaylistSelection()
        let limit = SmartPlaylistLimit(enabled: true, count: 5, by: .title)
        let defaultConfig = try selection.config(limit: limit, liveUpdating: true)
        XCTAssertEqual(defaultConfig.root.match, .all)
        XCTAssertEqual(defaultConfig.root.rules.map(\.field), [.energy, .danceability])
        XCTAssertEqual(MoodPlaylistSelection(config: defaultConfig)?.brightness, .init(lower: 0, upper: 1))
        XCTAssertEqual(try defaultConfig.root.rules[0].operand(), .range(0.25, 0.75))
        XCTAssertTrue(defaultConfig.liveUpdating)

        selection.brightness = .init(lower: 0.1, upper: 0.7)
        let constrained = try selection.config(limit: limit, liveUpdating: false)
        XCTAssertEqual(constrained.root.rules.map(\.field), [.energy, .danceability, .brightness])
        let restored = try XCTUnwrap(MoodPlaylistSelection(config: constrained))
        XCTAssertEqual(try restored.config(limit: constrained.limit, liveUpdating: constrained.liveUpdating), constrained)
        var grouped = constrained
        grouped.root.groups = [.init()]
        XCTAssertNil(MoodPlaylistSelection(config: grouped))
        XCTAssertEqual(try constrained.root.rules[2].operand(), .range(0.1, 0.7))
        XCTAssertEqual(constrained.limit, limit)
        XCTAssertFalse(constrained.liveUpdating)

        selection.danceability = .init(lower: 0.5, upper: 0.5)
        XCTAssertThrowsError(try selection.config(limit: limit, liveUpdating: false))
        selection.danceability = .init(lower: 0.5, upper: 1.01)
        XCTAssertThrowsError(try selection.config(limit: limit, liveUpdating: false))
    }

    func testMoodDensityGridBucketsBothAxesAndHandlesMissingFeatures() async throws {
        let (store, db) = try await makeStore(tracks: ["a", "b", "c", "d", "e"])
        let empty = try await store.moodDensityGrid()
        XCTAssertEqual(empty.totalCount, 5)
        XCTAssertEqual(empty.analyzedCount, 0)
        XCTAssertEqual(empty.counts.flatMap { $0 }.reduce(0, +), 0)
        try db.run("""
            INSERT INTO track_features (track_id, analyzed_at, energy, danceability) VALUES
                ('a', 'x', 1.0, 0.11), ('b', 'x', 0.98, 0.1),
                ('c', 'x', 0.05, 1.0), ('d', 'x', NULL, 0.5)
            """)
        let grid = try await store.moodDensityGrid()
        XCTAssertEqual(grid.counts.count, 32)
        XCTAssertEqual(grid.counts[0].count, 32)
        XCTAssertEqual(grid.counts[3][31], 2)
        XCTAssertEqual(grid.counts[31][1], 1)
        XCTAssertEqual(grid.analyzedCount, 3)
        XCTAssertEqual(grid.totalCount, 5)
        XCTAssertEqual(grid.counts.flatMap { $0 }.reduce(0, +), grid.analyzedCount)

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.moodDensityGrid()
        }
        do {
            _ = try await cancelled.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        await store.close()
    }

    func testSmartPlaylistsLiveFrozenAndFavorites() async throws {
        let (store, db) = try await makeStore(tracks: ["a", "b", "c", "d"])
        try db.run("UPDATE tracks SET is_favorite=1, play_count=5 WHERE id IN ('a','c')")
        try db.run("UPDATE tracks SET play_count=9 WHERE id='c'")
        try db.run("INSERT INTO genres (id,name,normalization_key) VALUES ('g','Rock','rock')")
        try db.run("INSERT INTO track_genres (track_id,genre_id,position) VALUES ('b','g',0),('d','g',0)")
        try db.run("INSERT INTO track_features (track_id,analyzed_at,energy,danceability) VALUES ('a','x',0.9,0.7),('b','x',0.2,0.7)")
        let rule = { (field: SmartRuleField, op: SmartRuleOperator, value: SmartRuleValue) in SmartRule(field: field, op: op, value: value) }
        let service = PlaylistService(repository: store, artwork: NoArtwork(), palette: NoPalette(), files: NativePlaylistFiles())

        let live = try await service.createSmart(name: "Favs", config: SmartPlaylistConfig(
            root: SmartRuleGroup(rules: [rule(.isFavorite, .is, .bool(true))]), liveUpdating: true))
        let frozen = try await service.createSmart(name: "Frozen", description: "Favorite tracks", config: SmartPlaylistConfig(
            root: SmartRuleGroup(rules: [rule(.isFavorite, .is, .bool(true))]),
            limit: SmartPlaylistLimit(enabled: true, count: 5, by: .mostPlayed), liveUpdating: false))
        let value16 = try await service.tracks(id: live.id).map(\.id)
        XCTAssertEqual(value16, ["a", "c"])
        let value17 = try await service.tracks(id: frozen.id).map(\.id)
        XCTAssertEqual(value17, ["c", "a"], "snapshot keeps limit order")
        XCTAssertEqual(try db.integers("SELECT count(*) FROM playlist_tracks WHERE playlist_id='\(live.id)'"), [0])

        try db.run("UPDATE tracks SET is_favorite=1 WHERE id='b'")
        let value18 = try await service.tracks(id: live.id).map(\.id)
        XCTAssertEqual(value18, ["a", "b", "c"])
        let value19 = try await service.tracks(id: frozen.id).map(\.id)
        XCTAssertEqual(value19, ["c", "a"], "frozen until saved again")
        let value20 = try await service.previewTracks(id: live.id, limit: 2).map(\.id)
        XCTAssertEqual(value20, ["a", "b"])
        let value21 = try await service.tracks(id: Playlist.favoritesID).map(\.id)
        XCTAssertEqual(value21, ["a", "b", "c"])
        let value22 = try await service.previewTracks(id: Playlist.favoritesID, limit: 1).map(\.id)
        XCTAssertEqual(value22, ["a"])

        try await service.updateSmartRules(id: frozen.id, config: SmartPlaylistConfig(
            root: SmartRuleGroup(match: .any, rules: [rule(.genre, .is, .text("Rock")),
                                                      rule(.energy, .between, .list([.number(0.8), .number(1)]))])),
                                           name: "Renamed Frozen")
        let value23 = try await service.tracks(id: frozen.id).map(\.id)
        XCTAssertEqual(value23, ["a", "b", "d"])
        let renamed = try await service.playlist(id: frozen.id)
        XCTAssertEqual(renamed.name, "Renamed Frozen")
        XCTAssertEqual(renamed.description, frozen.description)
        let renamedHits = try await store.search(SearchQuery("Renamed"))
        XCTAssertTrue(renamedHits.contains { $0.type == .playlist && $0.id == frozen.id })

        try db.run("CREATE TRIGGER fail_snapshot BEFORE INSERT ON playlist_tracks BEGIN SELECT RAISE(ABORT, 'snapshot'); END")
        do {
            try await service.updateSmartRules(id: frozen.id, config: SmartPlaylistConfig(
                root: SmartRuleGroup(rules: [rule(.genre, .is, .text("Rock"))])), name: "Failed Rename")
            XCTFail("Expected snapshot failure")
        } catch {
            let afterFailure = try await service.playlist(id: frozen.id)
            let tracksAfterFailure = try await service.tracks(id: frozen.id).map(\.id)
            XCTAssertEqual(afterFailure, renamed)
            XCTAssertEqual(tracksAfterFailure, value23)
        }
        try db.run("DROP TRIGGER fail_snapshot")
        try await service.updateSmartRules(id: frozen.id, config: SmartPlaylistConfig(
            root: SmartRuleGroup(rules: [rule(.genre, .isNot, .text("Rock")), rule(.addedAt, .inLastDays, .number(1))]),
            liveUpdating: true))
        let value24 = try await service.tracks(id: frozen.id).map(\.id)
        XCTAssertEqual(value24, ["a", "c"])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM playlist_tracks WHERE playlist_id='\(frozen.id)'"), [0], "live clears the snapshot")

        try db.run("UPDATE tracks SET release_date='2024-06' WHERE id='b'")
        try db.run("UPDATE tracks SET release_date='2024-09-10' WHERE id='d'")
        try db.run("UPDATE tracks SET original_date='2024' WHERE id='a'")
        try await service.updateSmartRules(id: frozen.id, config: SmartPlaylistConfig(
            root: SmartRuleGroup(rules: [rule(.year, .between, .list([.number(2024), .number(2024)]))]),
            liveUpdating: true))
        let releasedIn2024 = try await service.tracks(id: frozen.id).map(\.id)
        XCTAssertEqual(releasedIn2024, ["b", "d"])

        // Smart and system membership is never hand-edited.
        for (id, expected) in [(live.id, PlaylistError.smartTracksLocked), (Playlist.favoritesID, .systemPlaylist)] {
            do { try await service.addTracks(id: id, trackIDs: ["d"]); XCTFail("expected \(expected)") }
            catch { XCTAssertEqual(error as? PlaylistError, expected) }
            do { try await service.removeTracks(id: id, trackIDs: ["a"]); XCTFail("expected \(expected)") }
            catch { XCTAssertEqual(error as? PlaylistError, expected) }
        }
        do { try await service.delete(id: Playlist.favoritesID); XCTFail("expected system playlist") }
        catch { XCTAssertEqual(error as? PlaylistError, .systemPlaylist) }

        // Unreadable stored rules keep the list readable but fail evaluation.
        try db.run("UPDATE playlists SET rules='{\"root\":{\"rules\":[{\"field\":\"nope\",\"op\":\"is\",\"value\":1}]}}' WHERE id=?", values: [.text(live.id)])
        let value25 = try await service.playlists().count
        XCTAssertEqual(value25, 3)
        do { _ = try await service.tracks(id: live.id); XCTFail("expected invalid rule") }
        catch { XCTAssertEqual(error as? PlaylistError, .invalidRule) }
        await store.close()
    }

    func testServiceValidatesBeforeWritingAndPublishesChanges() async throws {
        let (store, db) = try await makeStore(tracks: ["a", "b"])
        let service = PlaylistService(repository: store, artwork: NoArtwork(), palette: NoPalette(), files: NativePlaylistFiles(), makeID: { "fixed" })
        let changes = await service.changes()
        var iterator = changes.makeAsyncIterator()
        do { _ = try await service.create(name: ""); XCTFail("expected empty name") }
        catch { XCTAssertEqual(error as? PlaylistError, .emptyName) }
        do { _ = try await service.createSmart(name: "Bad", config: SmartPlaylistConfig()); XCTFail("expected no rules") }
        catch { XCTAssertEqual(error as? PlaylistError, .noRules) }
        XCTAssertEqual(try db.integers("SELECT count(*) FROM playlists"), [1], "invalid input writes nothing")

        let playlist = try await service.create(name: "Mix")
        XCTAssertEqual(playlist.id, "fixed")
        let first = await iterator.next()
        XCTAssertEqual(first, .playlists)
        try await service.addTracks(id: "fixed", trackIDs: ["b", "a"])
        let second = await iterator.next()
        XCTAssertEqual(second, .tracks(playlistID: "fixed"))
        let value26 = try await service.tracks(id: "fixed").map(\.id)
        XCTAssertEqual(value26, ["b", "a"])
        try await service.removeTracks(id: "fixed", trackIDs: ["b", "a", "missing"])
        let removal = await iterator.next()
        XCTAssertEqual(removal, .tracks(playlistID: "fixed"))
        let remaining = try await service.tracks(id: "fixed")
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(try db.integers("SELECT count(*) FROM tracks"), [2])
        do { try await service.updateSmartRules(id: "fixed", config: SmartPlaylistConfig()); XCTFail("expected not smart") }
        catch { XCTAssertEqual(error as? PlaylistError, .notSmart) }
        do { _ = try await service.previewTracks(id: "fixed", limit: 0); XCTFail("expected invalid limit") }
        catch { XCTAssertEqual(error as? PlaylistError, .invalidLimit) }
        do { _ = try await service.tracks(id: "missing"); XCTFail("expected not found") }
        catch { XCTAssertEqual(error as? PlaylistError, .notFound) }
        let value27 = try await service.colors(id: "fixed")
        XCTAssertNil(value27)
        await service.shutdown()
        let end = await iterator.next()
        XCTAssertNil(end)
        await store.close()
    }

    @MainActor
    func testTrackMenuEndsWithDestructiveRemovalOnlyForManualPlaylists() throws {
        let store = SQLiteStore()
        let playlists = PlaylistService(repository: store, artwork: NoArtwork(), palette: NoPalette(), files: NativePlaylistFiles())
        let model = PlaybackModel(service: PlaybackService(repository: store, audio: SettingsAudio(),
                                                           power: SettingsPower(), notifier: SettingsNotifier()))
        let track = Track(id: "a")
        let now = Date()
        let manual = Playlist(id: "manual", name: "Manual", createdAt: now, updatedAt: now)
        let smart = Playlist(id: "smart", name: "Smart", isSmart: true, createdAt: now, updatedAt: now)
        let favorites = Playlist(id: Playlist.favoritesID, name: "Favorites", createdAt: now, updatedAt: now)
        let add: LocalizedStringKey = "context_menu.add_to_playlist"
        let remove: LocalizedStringKey = "context_menu.remove_from_playlist"

        for selection in [[track], [track, Track(id: "b")]] {
            var actions = TrackContextMenu.Actions(track: track, selection: selection, model: model,
                                                   allowsFavorites: true, open: { _ in }, openTrackInfo: nil)
            XCTAssertTrue(actions.items(playlists: playlists).contains { $0.title == add })
            for playlist in [manual, smart, favorites] {
                actions.playlist = playlist
                let items = actions.items(playlists: playlists)
                XCTAssertFalse(items.contains { $0.title == add })
                if playlist.id == manual.id {
                    let last = try XCTUnwrap(items.last)
                    XCTAssertEqual(last.title, remove)
                    XCTAssertEqual(last.icon, "trash")
                    XCTAssertTrue(last.dividerBefore)
                    XCTAssertEqual(last.role, .destructive)
                } else {
                    XCTAssertFalse(items.contains { $0.title == remove })
                }
            }
        }
    }

    // MARK: Fixtures

    private func makeStore(tracks: [String]) async throws -> (SQLiteStore, SQLiteConnection) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("playlists.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        let now = SQLiteStore.timestamp()
        for id in tracks {
            try db.run("INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at) VALUES (?,?,?,?,?,?)",
                       values: [.text("ar-" + id), .text("Artist " + id), .text(id), .text("artist " + id), .text(now), .text(now)])
            try db.run("INSERT INTO tracks (id,path,title,sort_title,mtime,created_at,updated_at) VALUES (?,?,?,?,0,?,?)",
                       values: [.text(id), .text("/Music/\(id).mp3"), .text(id), .text(id), .text(now), .text(now)])
            try db.run("INSERT INTO track_artists (track_id,artist_id,position) VALUES (?,?,0)", values: [.text(id), .text("ar-" + id)])
        }
        return (store, db)
    }
}

private struct NoArtwork: PlaylistCoverFiles {
    func importCover(_ url: URL, register: @Sendable (String) async throws -> Void) async throws {
        try await register("key")
    }
}

private struct NoPalette: ArtworkPaletteExtractor {
    func palette(for artworkKey: String) async throws -> ThemeColors? { nil }
}
