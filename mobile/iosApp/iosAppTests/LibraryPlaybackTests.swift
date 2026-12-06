import AVFoundation
import SharedLogic
import SwiftUI
import XCTest
@testable import Airmedy

/// The playback port over the SQLite library mirror, against a temporary database.
final class LibraryPlaybackTests: XCTestCase {
    private var directory: URL!
    private var store: IOSLibrarySyncStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        store = try IOSLibrarySyncStore(filesDirectory: directory)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(IOSLibrarySyncStore.assetsDirectory),
                                                withIntermediateDirectories: true)
        let database = store.database
        try database.execute("INSERT INTO sync_plans(planId, desktopId, manifestJson, state, active) VALUES('plan', 'desk', '{}', 'active', 1)")
        try insertTrack("t1", album: "al1", audio: true, analysis: #"{"loudness_lufs": -9.5, "true_peak": -0.3}"#)
        try insertTrack("t2", album: "al1", audio: true, analysis: #"{"loudness_lufs": -12, "true_peak": -1}"#)
        try insertTrack("t3", album: "al2", audio: false, analysis: nil)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func testResolvesDownloadedTracksOnly() throws {
        let item = try XCTUnwrap(store.playbackItem(trackID: "t1"))
        XCTAssertEqual(item.title, "Song t1")
        XCTAssertEqual(item.artist, "Artist")
        XCTAssertEqual(item.albumArtist, "Album Artist")
        XCTAssertEqual(item.durationHint, 215)
        XCTAssertEqual(item.loudness, PlaybackItem.Loudness(lufs: -9.5, truePeak: -0.3))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.audioURL.path))
        XCTAssertNil(try store.playbackItem(trackID: "t3"))
        XCTAssertNil(try store.playbackItem(trackID: "missing"))
        XCTAssertEqual(try store.availableTrackIDs(["t1", "t2", "t3", "missing"]), ["t1", "t2"])
        XCTAssertEqual(try store.queueEntries(["t2", "t3"]).keys.sorted(), ["t2", "t3"])
        XCTAssertEqual(try store.albumLoudness(albumID: "al1").count, 2)
        XCTAssertTrue(try store.hasLoudnessAnalysis())
    }

    func testMoodRadioUsesOnlyCompleteDownloadedAnalysisFromEnabledSnapshot() throws {
        let features = #"{"energy":0.5,"danceability":"0.6","brightness":0.7,"tempo":110}"#
        try insertTrack("seed", album: "al1", audio: true, analysis: features)
        try insertTrack("undownloaded", album: "al2", audio: false, analysis: features)
        try insertTrack("invalid", album: "al2", audio: true,
                        analysis: #"{"energy":true,"danceability":0.6,"brightness":0.7,"tempo":110}"#)
        XCTAssertTrue(try store.moodRadioTracks().isEmpty)

        try store.database.execute("UPDATE sync_plans SET manifestJson = '{\"library_analysis_enabled\":true}'")
        try store.database.execute("UPDATE sync_tracks SET rawJson = '{\"artists\":[{\"id\":\"a1\"}]}' WHERE trackId = 'seed'")
        let tracks = try store.moodRadioTracks()
        XCTAssertEqual(tracks.map(\.id), ["seed"])
        XCTAssertEqual(tracks.first?.albumId, "al1")
        XCTAssertEqual(tracks.first?.primaryArtistId, "a1")
    }

    @MainActor
    func testPreviousRewindsCompletedTrackBeforeMovingBackInQueue() async throws {
        let relativePath = "\(IOSLibrarySyncStore.assetsDirectory)/previous.wav"
        try writeSilentTrack(seconds: 4, relativePath: relativePath)
        try store.database.execute("UPDATE sync_assets SET relativePath = ?", .text(relativePath))

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = PlaybackSessionStore(defaults: defaults)
        let ids = ["t1", "t2"]
        session.save(.init(snapshot: PlaybackQueueSnapshot(originalTrackIds: ids, activeTrackIds: ids,
                    currentIndex: 1, shuffle: false, repeatMode: .off), positionMs: 3_250))
        let controls = NowPlayingControls(favoriteMembership: { _ in nil }, updateFavoriteMembership: { _, _ in })
        defer { controls.teardown() }
        let service = PlaybackService(library: store, sessionStore: session, controls: controls, deviceID: { nil })
        await service.start(settings: PlaybackSettings(), onNormalizationUnavailable: {})

        let rewoundWhileLoaded = await service.previous()
        XCTAssertEqual(rewoundWhileLoaded, "t2")
        await service.seek(to: 3.25)
        let updates = await service.updates()
        let completed = expectation(description: "The last track finished naturally")
        let observer = Task {
            for await snapshot in updates where snapshot.status == .paused && snapshot.position == 4 {
                completed.fulfill()
                return
            }
        }
        defer { observer.cancel() }
        await service.resume()
        await fulfillment(of: [completed], timeout: 5)

        let rewound = await service.previous()
        XCTAssertEqual(rewound, "t2")
        var snapshots = await service.updates().makeAsyncIterator()
        let snapshot = await snapshots.next()
        XCTAssertEqual(snapshot?.position, 0)
        XCTAssertEqual(snapshot?.status, .paused)
        XCTAssertEqual(snapshot?.queue.currentIndex, 1)

        let previous = await service.previous()
        XCTAssertEqual(previous, "t1")
        await service.clearQueue()
    }

    @MainActor
    func testMoodRadioPreservesCurrentTrackRefillsAndEndsWhenAnalysisIsDisabled() async throws {
        let features = #"{"energy":0.5,"danceability":0.6,"brightness":0.7,"tempo":110}"#
        try store.database.execute("UPDATE sync_plans SET manifestJson = '{\"library_analysis_enabled\":true}'")
        for index in 0...20 {
            try insertTrack("radio-\(index)", album: "al1", audio: true, analysis: features)
        }
        let relativePath = "\(IOSLibrarySyncStore.assetsDirectory)/radio.wav"
        try writeSilentTrack(seconds: 1, relativePath: relativePath)
        try store.database.execute("UPDATE sync_assets SET relativePath = ? WHERE assetId LIKE 'audio:radio-%'", .text(relativePath))

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = PlaybackSessionStore(defaults: defaults)
        session.save(.init(snapshot: PlaybackQueueSnapshot(originalTrackIds: ["radio-0"], activeTrackIds: ["radio-0"],
                    currentIndex: 0, shuffle: false, repeatMode: .off), positionMs: 250))
        let controls = NowPlayingControls(favoriteMembership: { _ in nil }, updateFavoriteMembership: { _, _ in })
        defer { controls.teardown() }
        let service = PlaybackService(library: store, sessionStore: session, controls: controls, deviceID: { nil })

        func snapshot() async throws -> PlaybackSnapshot {
            var updates = await service.updates().makeAsyncIterator()
            let value = await updates.next()
            return try XCTUnwrap(value)
        }

        await service.start(settings: PlaybackSettings(), onNormalizationUnavailable: {})
        let restored = try await snapshot()
        XCTAssertEqual(restored.status, .paused)
        XCTAssertEqual(restored.position, 0.25)
        await service.startMoodRadio(seedID: "radio-0")
        let initial = try await snapshot()
        XCTAssertTrue(initial.moodRadioActive)
        XCTAssertEqual(initial.item?.trackID, "radio-0")
        XCTAssertEqual(initial.status, .paused)
        XCTAssertEqual(initial.position, restored.position)
        XCTAssertEqual(initial.queue.trackIDs.count, 16)

        for _ in 0..<13 { await service.next() }
        let refilled = try await snapshot()
        XCTAssertEqual(refilled.queue.currentIndex, 13)
        XCTAssertEqual(Array(refilled.queue.trackIDs.prefix(16)), initial.queue.trackIDs)
        XCTAssertEqual(Set(refilled.queue.trackIDs).count, 21)

        try store.database.execute("UPDATE sync_plans SET manifestJson = '{\"library_analysis_enabled\":false}'")
        await service.libraryChanged()
        let disabled = try await snapshot()
        XCTAssertFalse(disabled.moodRadioActive)
        XCTAssertTrue(disabled.moodRadioEligibleTrackIDs.isEmpty)
        XCTAssertEqual(disabled.queue, refilled.queue)
        await service.clearQueue()
    }

    func testRecentlyAddedUsesActiveTrackMenuMetadata() async throws {
        try store.database.execute("""
            UPDATE sync_tracks SET createdAt = '2026-11-01', rawJson = '{
                "album":{"title":"Album One"},"artists":[{"id":"a1","name":"Artist One"}],"duration":215
            }' WHERE trackId = 't1'
            """)
        try store.database.execute("INSERT INTO sync_plans VALUES('staging', 'desk', '{}', 'staging', 0)")
        try store.database.execute("UPDATE sync_tracks SET planId = 'staging' WHERE trackId = 't3'")

        let recent = try await store.recentlyAddedTracks()
        XCTAssertEqual(Set(recent.map(\.id)), ["t1", "t2"])
        let recentTrack = try XCTUnwrap(recent.first { $0.id == "t1" })
        XCTAssertEqual(recentTrack.lyricsArtist, "Artist One")
        XCTAssertEqual(recentTrack.duration, 215)
        XCTAssertEqual(recentTrack.links.albumID, "al1")
        XCTAssertEqual(recentTrack.links.artists.map(\.id), ["a1"])
    }

    func testHomeRanksActiveTracksFromListeningHistoryAndPlayCounts() async throws {
        let initial = try await store.homeTracks()
        XCTAssertTrue(initial.keepListening.isEmpty)
        XCTAssertTrue(initial.mostPlayed.isEmpty)
        XCTAssertEqual(initial.forgotten.map(\.id), ["t1", "t2", "t3"])

        try insertTrack("t4", album: "al2", audio: false, analysis: nil)
        try store.database.execute("INSERT INTO sync_plans VALUES('staging', 'desk', '{}', 'staging', 0)")
        try store.database.execute("UPDATE sync_tracks SET planId = 'staging', playCount = 99 WHERE trackId = 't4'")
        try store.database.execute("""
            UPDATE sync_tracks SET playCount = 1, rawJson = CASE trackId
                WHEN 't1' THEN '{"sort_title":"Zulu","updated_at":"2026-10-01","duration":215,"album":{"title":"Album One"}}'
                ELSE '{"sort_title":"Điệp","updated_at":"2026-12-01"}'
            END WHERE trackId IN ('t1', 't2')
            """)
        try store.database.execute("""
            INSERT INTO listening_sessions VALUES
                ('s1', 'desktop', 't1', 1000, 3000, 2, 0),
                ('s2', 'phone', 't1', 0, 1000, 1, 0),
                ('s3', 'phone', 't2', 0, 2000, 2, 0),
                ('s4', 'phone', 't4', 0, 4000, 4, 1)
            """)

        let home = try await store.homeTracks()
        XCTAssertEqual(home.keepListening.map(\.id), ["t1", "t2"])
        XCTAssertEqual(home.mostPlayed.map(\.id), ["t2", "t1"])
        XCTAssertEqual(home.forgotten.map(\.id), ["t3", "t1", "t2"])
        XCTAssertEqual(home.keepListening.first?.duration, 215)
        XCTAssertEqual(home.keepListening.first?.links.albumID, "al1")

        try store.recordListening(ListeningWriteQualifiedPlay(sourceDeviceId: "phone", trackId: "t1", occurredAt: 5000))
        let afterPlay = try await store.homeTracks()
        XCTAssertEqual(afterPlay.mostPlayed.map(\.id), ["t1", "t2"])
    }

    func testHomeCapsEachSection() async throws {
        for index in 0..<29 {
            try insertTrack("home-\(index)", album: "al1", audio: false, analysis: nil)
        }
        try store.database.execute("UPDATE sync_tracks SET playCount = 1")
        try store.database.execute("""
            INSERT INTO listening_sessions
            SELECT trackId, 'phone', trackId, 0, 1000, 1, 0 FROM sync_tracks
            """)
        let home = try await store.homeTracks()
        XCTAssertEqual([home.keepListening.count, home.mostPlayed.count, home.forgotten.count], [28, 28, 28])
    }

    func testPlayerTrackMenuUsesActiveLinksAndEffectiveFavoriteMembership() async throws {
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = '{
                "album":{"title":"Album One"},"artists":[
                    {"id":"a1","name":"Artist One"},{"id":"a1","name":"Duplicate"},
                    {"id":"a2","name":"Artist Two"},{"id":" ","name":"No Link"}
                ],"duration":215,"is_favorite":true
            }' WHERE trackId = 't1'
            """)
        try store.database.execute("INSERT INTO sync_plans VALUES('staging', 'desk', '{}', 'staging', 0)")
        try store.database.execute("UPDATE sync_tracks SET planId = 'staging' WHERE trackId = 't3'")

        let initial = try await store.trackMenuContext(trackID: "t1")
        let context = try XCTUnwrap(initial)
        XCTAssertEqual(context.track.links.albumID, "al1")
        XCTAssertEqual(context.track.links.artists.map(\.id), ["a1", "a2"])
        XCTAssertEqual(context.track.lyricsArtist, "Artist One")
        XCTAssertTrue(context.isFavorite)

        try await store.updateTrackMembership(["t1"], playlistID: LibraryPlaylist.favoritesID, isMember: false)
        let removed = try await store.trackMenuContext(trackID: "t1")
        XCTAssertEqual(removed?.isFavorite, false)

        try await store.updateTrackMembership(["t1"], playlistID: LibraryPlaylist.favoritesID, isMember: true)
        let restored = try await store.trackMenuContext(trackID: "t1")
        let staging = try await store.trackMenuContext(trackID: "t3")
        XCTAssertEqual(restored?.isFavorite, true)
        XCTAssertNil(staging)
    }

    @MainActor
    func testNowPlayingChangesFavoritesOnlyForThePublishedTrack() async throws {
        let store = try XCTUnwrap(self.store)
        let controls = NowPlayingControls(
            favoriteMembership: { try await store.trackMenuContext(trackID: $0)?.isFavorite },
            updateFavoriteMembership: { trackID, isFavorite in
                try await store.updateTrackMembership([trackID], playlistID: LibraryPlaylist.favoritesID,
                                                      isMember: isFavorite)
            })
        defer { controls.clear() }
        var info = NowPlayingInfo(trackID: "t1", title: "Song", artist: "Artist", album: "Album", duration: 215,
                                  position: 0, playing: true, queueIndex: 0, queueCount: 2)
        controls.update(info)
        await controls.setFavorite(true, for: "t1")
        let added = try await store.favoriteTrackIDs()
        XCTAssertEqual(added, ["t1"])

        await controls.setFavorite(false, for: "t1")
        let removed = try await store.favoriteTrackIDs()
        XCTAssertTrue(removed.isEmpty)

        info.trackID = "t2"
        controls.update(info)
        await controls.setFavorite(true, for: "t1")
        controls.clear()
        await controls.setFavorite(true, for: "t2")
        let afterStaleCommands = try await store.favoriteTrackIDs()
        XCTAssertTrue(afterStaleCommands.isEmpty)
    }

    func testLibrarySearchRanksActiveResultsAndMatchesMetadataAcrossGroups() async throws {
        try store.database.execute("INSERT INTO sync_plans VALUES('staging', 'desk', '{}', 'staging', 0)")
        try store.database.execute("UPDATE sync_tracks SET planId = 'staging', title = 'Điệp' WHERE trackId = 't3'")
        try store.database.execute("""
            UPDATE sync_tracks SET title = 'Điệp khúc', artists = 'AC/DC', album = 'Đi xa', rawJson = ? WHERE trackId = 't1'
            """, .text(#"{"sort_title":"A","album":{"title":"Đi xa"},"artists":[{"id":"a","name":"AC/DC"}],"genres":[{"name":"Electronic Pop"}],"composers":[{"id":"c","name":"Claude Debussy"}]}"#))
        try store.database.execute("UPDATE sync_tracks SET title = 'Điệp', rawJson = '{\"sort_title\":\"Z\"}' WHERE trackId = 't2'")
        try store.database.execute("""
            INSERT INTO sync_playlists VALUES ('plan', 'mix', 'Mix', '["t1"]', '{"playlist":{"description":"Late night"}}')
            """)
        let source = try await LibrarySearchResults(
            tracks: store.libraryTracks(includeSearchMetadata: true), albums: store.libraryAlbums(),
            artists: store.libraryEntities(.artists), playlists: store.libraryPlaylists(), composers: store.libraryEntities(.composers)
        )

        let ranked = try await source.matching("  diep ", favoritesName: "Favorites")
        XCTAssertEqual(ranked.tracks.map(\.id), ["t2", "t1"])
        let metadata = try await source.matching("dc elec xa", favoritesName: "Favorites")
        XCTAssertEqual(metadata.tracks.map(\.id), ["t1"])
        let album = try await source.matching("di xa", favoritesName: "Favorites")
        XCTAssertEqual(album.albums.map(\.id), ["al1"])
        let artist = try await source.matching("ac/dc", favoritesName: "Favorites")
        XCTAssertEqual(artist.artists.map(\.id), ["a"])
        let playlist = try await source.matching("night", favoritesName: "Favorites")
        XCTAssertEqual(playlist.playlists.map(\.id), ["mix"])
        let composer = try await source.matching("deb", favoritesName: "Favorites")
        XCTAssertEqual(composer.composers.map(\.id), ["c"])
        let empty = try await source.matching("---", favoritesName: "Favorites")
        XCTAssertTrue(empty.isEmpty)
    }

    func testTrackSearchAndIndexFollowVisibleTextAndSortNames() async throws {
        try store.database.execute("""
            UPDATE sync_tracks SET title = 'Đi Giữa Trời', artists = 'Ngô Lan Hương',
                rawJson = '{"sort_title":"Đi Giữa Trời","artists":[{"sort_name":"Hương"}]}' WHERE trackId = 't1'
            """)
        try store.database.execute("UPDATE sync_tracks SET title = '99 Songs' WHERE trackId = 't2'")
        let tracks = try await store.libraryTracks()

        let byName = try await LibraryTrackResults.make(from: tracks, query: "", sort: .name, ascending: true)
        XCTAssertEqual(byName.sections.compactMap(\.label), ["D", "S", "#"])
        XCTAssertEqual(byName.trackIDs, ["t1", "t3", "t2"])

        let byArtist = try await LibraryTrackResults.make(from: tracks, query: "Ngo Lan Huong", sort: .artist, ascending: false)
        XCTAssertEqual(byArtist.sections.compactMap(\.label), ["H"])
        XCTAssertEqual(byArtist.trackIDs, ["t1"])

        let byTitle = try await LibraryTrackResults.make(from: tracks, query: " di giua ", sort: .name, ascending: true)
        XCTAssertEqual(byTitle.trackIDs, ["t1"])
    }

    func testEmptyTrackSearchCommitsAfterDragging48PointsInEitherDirection() {
        XCTAssertFalse(LibrarySearchSnap.opens(offset: 5, slotHeight: 52, wasOpen: false))
        XCTAssertTrue(LibrarySearchSnap.opens(offset: 4, slotHeight: 52, wasOpen: false))
        XCTAssertTrue(LibrarySearchSnap.opens(offset: 47, slotHeight: 52, wasOpen: true))
        XCTAssertFalse(LibrarySearchSnap.opens(offset: 48, slotHeight: 52, wasOpen: true))
    }

    func testTrackSortReadsActiveSnapshotAndLocalPlayCounts() async throws {
        try store.database.execute("INSERT INTO sync_plans VALUES('staging', 'desk', '{}', 'staging', 0)")
        try store.database.execute("UPDATE sync_tracks SET planId = 'staging' WHERE trackId = 't3'")
        try store.database.execute("UPDATE sync_tracks SET playCount = 10 WHERE trackId = 't2'")

        let tracks = try await store.libraryTracks()
        let result = try await LibraryTrackResults.make(from: tracks, query: "", sort: .playCount, ascending: false)
        XCTAssertEqual(result.trackIDs, ["t2", "t1"])
        XCTAssertEqual(result.sections.count, 1)
        XCTAssertNil(result.sections.first?.label)

        try store.clearAll()
        let cleared = try await store.libraryTracks()
        XCTAssertTrue(cleared.isEmpty)
    }

    func testTrackMembershipRemovalsProjectImmediatelyAndReconcileInOrder() async throws {
        try store.database.execute("""
            INSERT INTO sync_playlists VALUES
                ('plan', 'mix', 'Mix', '["t1","t2"]', '{}'),
                ('plan', 'smart', 'Smart', '["t1"]', '{"playlist":{"is_smart":true}}')
            """)
        try store.database.execute("UPDATE sync_tracks SET rawJson = '{\"is_favorite\":true}' WHERE trackId = 't2'")

        try await store.updateTrackMembership(["t2"], playlistID: LibraryPlaylist.favoritesID, isMember: false)
        try await store.updateTrackMembership(["t1"], playlistID: "mix", isMember: false)
        try await store.addTracksToPlaylist(["t1"], playlistID: "mix")
        try await store.updateTrackMembership(["t2"], playlistID: "mix", isMember: false)
        do {
            try await store.updateTrackMembership(["t1"], playlistID: "smart", isMember: false)
            XCTFail("Smart playlists are read-only")
        } catch LibraryStoreError.playlistUnavailable {}

        var playlists = try await store.libraryPlaylists()
        XCTAssertEqual(playlists.first?.trackIDs, [])
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.trackIDs, ["t1"])
        let favoriteIDs = try await store.favoriteTrackIDs()
        XCTAssertEqual(favoriteIDs, [])
        let pending = try await store.pendingPlaylistMutations()
        XCTAssertEqual(pending.map(\.operation), [.setFavorite, .removeTrack, .addTrack, .removeTrack])
        XCTAssertEqual(pending.first?.payload.isFavorite?.boolValue, false)

        try await store.acknowledgePlaylistMutations(results: pending.enumerated().map { index, mutation in
            PlaylistMutationResult(mutationId: mutation.mutationId, status: index == 3 ? .rejected : .applied)
        })
        playlists = try await store.libraryPlaylists()
        XCTAssertEqual(playlists.first?.trackIDs, [])
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.trackIDs, ["t2", "t1"])
    }

    func testPlaylistMovesProjectByAnchorsAndQueueInOrder() async throws {
        try store.database.execute("""
            INSERT INTO sync_playlists VALUES
                ('plan', 'mix', 'Mix', '["t1","t2","t3"]', '{}'),
                ('plan', 'smart', 'Smart', '["t1","t2"]', '{"playlist":{"is_smart":true}}')
            """)

        // Drop t3 between t1 and t2, then t1 after t2 whose next anchor no longer survives.
        try await store.moveTrack("t3", playlistID: "mix", previousTrackID: "t1", nextTrackID: "t2")
        try await store.moveTrack("t1", playlistID: "mix", previousTrackID: "t2", nextTrackID: "gone")
        var mix = try await store.libraryPlaylists().first { $0.id == "mix" }
        XCTAssertEqual(mix?.trackIDs, ["t3", "t2", "t1"])

        // A move carries no membership state: removing the moved track still applies.
        try await store.updateTrackMembership(["t1"], playlistID: "mix", isMember: false)
        mix = try await store.libraryPlaylists().first { $0.id == "mix" }
        XCTAssertEqual(mix?.trackIDs, ["t3", "t2"])

        for playlistID in [LibraryPlaylist.favoritesID, "smart"] {
            do {
                try await store.moveTrack("t2", playlistID: playlistID, previousTrackID: nil, nextTrackID: "t1")
                XCTFail("\(playlistID) has no manual order")
            } catch LibraryStoreError.playlistUnavailable {}
        }

        let pending = try await store.pendingPlaylistMutations()
        XCTAssertEqual(pending.map(\.operation), [.moveTrack, .moveTrack, .removeTrack])
        XCTAssertEqual(pending.compactMap(\.payload.trackId), ["t3", "t1", "t1"])
        XCTAssertEqual(pending.map(\.payload.previousTrackId), ["t1", "t2", nil])
        XCTAssertEqual(pending.map(\.payload.nextTrackId), ["t2", "gone", nil])
        XCTAssertNil(pending.first?.payload.isFavorite)

        // A rejected move stops projecting; the accepted one stays until the snapshot.
        try await store.acknowledgePlaylistMutations(results: [
            PlaylistMutationResult(mutationId: pending[0].mutationId, status: .rejected),
            PlaylistMutationResult(mutationId: pending[1].mutationId, status: .applied),
        ])
        mix = try await store.libraryPlaylists().first { $0.id == "mix" }
        XCTAssertEqual(mix?.trackIDs, ["t2", "t3"])
    }

    func testPlaylistMoveAnchorsAndPlacement() {
        let first = LibraryPlaylist.moveAnchors(["a", "b", "c"], trackID: "a")
        XCTAssertEqual([first.previous, first.next], [nil, "b"])
        let last = LibraryPlaylist.moveAnchors(["a", "b", "c"], trackID: "c")
        XCTAssertEqual([last.previous, last.next], ["b", nil])
        let missing = LibraryPlaylist.moveAnchors(["a"], trackID: "missing")
        XCTAssertEqual([missing.previous, missing.next], [nil, nil])
        XCTAssertEqual(LibraryPlaylist.moving("c", in: ["a", "b", "c"], previousTrackID: "a", nextTrackID: "b"),
                       ["a", "c", "b"])
        XCTAssertEqual(LibraryPlaylist.moving("a", in: ["a", "b", "c"], previousTrackID: "c", nextTrackID: nil),
                       ["b", "c", "a"])
        XCTAssertEqual(LibraryPlaylist.moving("b", in: ["a", "b", "c"], previousTrackID: "x", nextTrackID: "y"),
                       ["a", "c", "b"])
    }

    func testReorderDragStaysWithinTheTrackListAndShiftsNeighbors() {
        var drag = LibraryPlaylistReorderDrag(trackID: "b", trackIDs: ["a", "b", "c", "d"], heights: [50, 60, 50, 50])
        XCTAssertEqual(drag.startIndex, 1)

        // Above the first row and below the last row, the row rests at the list edge.
        drag.translation = -500
        XCTAssertEqual(drag.offset, -50)
        XCTAssertEqual(drag.targetIndex, 0)
        XCTAssertTrue(drag.reachesEdge(movingDown: false))
        XCTAssertFalse(drag.reachesEdge(movingDown: true))
        XCTAssertEqual(drag.rowOffset(at: 0), 60)
        XCTAssertEqual(drag.reorderedIDs, ["b", "a", "c", "d"])
        drag.translation = 500
        XCTAssertEqual(drag.offset, 100)
        XCTAssertEqual(drag.reorderedIDs, ["a", "c", "d", "b"])
        XCTAssertTrue(drag.reachesEdge(movingDown: true))

        // A neighbor is passed once the row covers half of it; auto-scroll counts toward the offset.
        drag.translation = 20
        XCTAssertEqual(drag.targetIndex, 1)
        drag.scrollDelta = 10
        XCTAssertEqual(drag.targetIndex, 2)
        XCTAssertEqual(drag.rowOffset(at: 1), 30)
        XCTAssertEqual(drag.rowOffset(at: 2), -60)
        XCTAssertEqual(drag.rowOffset(at: 3), 0)
        XCTAssertEqual(drag.reorderedIDs, ["a", "c", "b", "d"])
    }

    @MainActor
    func testReorderAutoScrollFollowsTheFingerInTheVisibleViewport() {
        let scroll = LibraryPlaylistReorderScroll()
        scroll.viewportFrame = CGRect(x: 0, y: 40, width: 390, height: 800)
        let insets = EdgeInsets(top: 100, leading: 0, bottom: 120, trailing: 0)
        scroll.record(ScrollGeometry(contentOffset: CGPoint(x: 0, y: 500), contentSize: CGSize(width: 390, height: 3000),
                                     contentInsets: insets, containerSize: CGSize(width: 390, height: 800)))
        let visibleBottom = 40 + 800 - 120.0
        let tick = 1.0 / 60
        scroll.rowHeight = 56

        // Nothing scrolls before a row is lifted, or while it is held still mid-screen.
        XCTAssertEqual(scroll.nextStep(elapsed: tick), 0)
        scroll.liftY = 40 + 400
        scroll.fingerY = 40 + 400
        XCTAssertEqual(scroll.nextStep(elapsed: tick), 0)

        // A fully visible row nudged toward the bottom does not scroll until it crosses the edge.
        scroll.liftY = visibleBottom - 100
        scroll.fingerY = visibleBottom - 70
        XCTAssertEqual(scroll.nextStep(elapsed: tick), 0)
        scroll.fingerY = visibleBottom - 20
        XCTAssertGreaterThan(scroll.nextStep(elapsed: tick), 0)

        // A row lifted while crossing the bottom edge waits until the finger heads down past the
        // lift point, and moving it up never scrolls down.
        scroll.liftY = visibleBottom - 20
        scroll.fingerY = visibleBottom - 20
        XCTAssertEqual(scroll.nextStep(elapsed: tick), 0)
        scroll.fingerY = visibleBottom - 40
        XCTAssertEqual(scroll.nextStep(elapsed: tick), 0)
        scroll.fingerY = visibleBottom - 10
        let slow = scroll.nextStep(elapsed: tick)
        scroll.fingerY = visibleBottom + 40
        let fast = scroll.nextStep(elapsed: tick)
        XCTAssertGreaterThan(slow, 0)
        XCTAssertGreaterThan(fast, slow)
        XCTAssertLessThanOrEqual(fast, 520 * tick + 0.001)

        scroll.liftY = 40 + 400
        scroll.fingerY = 40 + 100 + 10
        XCTAssertLessThan(scroll.nextStep(elapsed: tick), 0)

        // The scroll range ends at either inset.
        scroll.record(ScrollGeometry(contentOffset: CGPoint(x: 0, y: -100), contentSize: CGSize(width: 390, height: 3000),
                                     contentInsets: insets, containerSize: CGSize(width: 390, height: 800)))
        XCTAssertEqual(scroll.nextStep(elapsed: tick), 0)
    }

    func testMigratesVersionSixEditsWithMoveAnchors() async throws {
        try store.database.execute("INSERT INTO sync_playlists VALUES ('plan', 'mix', 'Mix', '[\"t1\",\"t2\"]', '{}')")
        try await store.updateTrackMembership(["t2"], playlistID: "mix", isMember: false)
        try restoreLegacyPlaylistSchema(version: 6)

        let upgraded = try IOSLibrarySyncStore(filesDirectory: directory)
        XCTAssertEqual(upgraded.database.userVersion, IOSLibrarySyncStore.schemaVersion)
        try await upgraded.addTracksToPlaylist(["t2"], playlistID: "mix")
        try await upgraded.moveTrack("t2", playlistID: "mix", previousTrackID: nil, nextTrackID: "t1")
        let mix = try await upgraded.libraryPlaylists().first { $0.id == "mix" }
        XCTAssertEqual(mix?.trackIDs, ["t2", "t1"])
        let pending = try await upgraded.pendingPlaylistMutations()
        XCTAssertEqual(pending.map(\.operation), [.removeTrack, .addTrack, .moveTrack])
    }

    func testEntityPlaylistMembershipTogglesTheCompleteGroup() async throws {
        try store.database.execute("INSERT INTO sync_playlists VALUES ('plan', 'mix', 'Mix', '[\"t3\",\"t2\"]', '{}')")
        let group = ["t2", "t1"]
        let mode = LibraryPlaylistPicker.Mode.entityMembership

        let before = try await store.libraryPlaylists().first { $0.id == "mix" }
        XCTAssertFalse(mode.hasMembership(trackIDs: group, playlistTrackIDs: try XCTUnwrap(before).trackIDs))
        try await store.updateTrackMembership(group, playlistID: "mix", isMember: true)

        let afterAdding = try await store.libraryPlaylists().first { $0.id == "mix" }
        let addedIDs = try XCTUnwrap(afterAdding).trackIDs
        XCTAssertEqual(addedIDs, ["t3", "t2", "t1"])
        XCTAssertTrue(mode.hasMembership(trackIDs: group, playlistTrackIDs: addedIDs))
        XCTAssertFalse(LibraryPlaylistPicker.Mode.entityAdd.hasMembership(trackIDs: group, playlistTrackIDs: addedIDs))

        try await store.updateTrackMembership(group, playlistID: "mix", isMember: false)
        let afterRemoving = try await store.libraryPlaylists().first { $0.id == "mix" }
        XCTAssertEqual(afterRemoving?.trackIDs, ["t3"])
        let pending = try await store.pendingPlaylistMutations()
        XCTAssertEqual(pending.map(\.operation), [.addTrack, .removeTrack, .removeTrack])
        XCTAssertEqual(pending.compactMap(\.payload.trackId), ["t1", "t2", "t1"])
    }

    func testMigratesVersionFivePlaylistAdditionsWithTheirAcknowledgements() async throws {
        try restoreLegacyPlaylistSchema(version: 5)
        try store.database.execute("""
            INSERT INTO playlist_additions VALUES ('favorites', 't1', 'favorite-t1', 1, 0), ('mix', 't2', 'mix-t2', 2, 1)
            """)
        try store.database.execute("INSERT INTO sync_playlists VALUES ('plan', 'mix', 'Mix', '[]', '{}')")

        let upgraded = try IOSLibrarySyncStore(filesDirectory: directory)
        let playlists = try await upgraded.libraryPlaylists()
        XCTAssertEqual(playlists.first?.trackIDs, ["t1"])
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.trackIDs, ["t2"])
        let pending = try await upgraded.pendingPlaylistMutations()
        XCTAssertEqual(pending.map(\.mutationId), ["favorite-t1"])
        XCTAssertEqual(pending.first?.payload.isFavorite?.boolValue, true)
    }

    func testTrackMenuLinksUseSyncedAlbumAndArtistIdentities() async throws {
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = '{"album":{"title":"Album One"},"artists":[
                {"id":"a1","name":"Artist One"},{"id":"a1","name":"Duplicate"},"legacy",
                {"id":"a2","name":"Artist Two"},{"id":"a3","name":"  "}]}'
            WHERE trackId = 't1'
            """)
        let tracks = try await store.libraryTracks(entityID: "a2")
        XCTAssertEqual(tracks.map(\.id), ["t1"])
        XCTAssertEqual(tracks.first?.links.albumID, "al1")
        XCTAssertEqual(tracks.first?.links.artists.map(\.name), ["Artist One", "Artist Two"])
        let albums = try await store.libraryAlbums(albumID: "al1")
        XCTAssertEqual(albums.map(\.id), ["al1"])
        XCTAssertEqual(albums.first?.tracks.first { $0.id == "t1" }?.links.artists.map(\.id), ["a1", "a2"])
    }

    func testEntityListsUseActiveSnapshotIdentitiesAndArtwork() async throws {
        let relativePath = "\(IOSLibrarySyncStore.assetsDirectory)/artist.jpg"
        let artworkURL = directory.appendingPathComponent(relativePath)
        try Data([0]).write(to: artworkURL)
        try store.database.execute("""
            INSERT INTO sync_assets VALUES ('plan', 'artwork:portrait', 'artwork', 'hash', 1, ?)
            """, .text(relativePath))
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = '{
                "artists":["legacy",{"id":"a1","name":"Điệp"},{"id":"a1","name":"Duplicate"},{"id":"a2","name":"Điệp"}],
                "composers":[{"id":"c1","name":"Điệp"}],"genres":[{"id":"g1","title":"Rock"}]
            }' WHERE trackId = 't1'
            """)
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = '{
                "artists":[{"id":"a1","name":"Điệp","sort_name":"Zed","artwork_key_local":"portrait"}],
                "genres":[{"id":"g1","name":"Rock"}]
            }' WHERE trackId = 't2'
            """)
        try store.database.execute("INSERT INTO sync_plans VALUES ('staging', 'desk', '{}', 'staging', 0)")
        try store.database.execute("""
            UPDATE sync_tracks SET planId = 'staging', rawJson = '{"artists":[{"id":"a3","name":"Staged"}]}'
            WHERE trackId = 't3'
            """)

        let artists = try await store.libraryEntities(.artists)
        XCTAssertEqual(Set(artists.map(\.id)), ["a1", "a2"])
        let artist = try XCTUnwrap(artists.first { $0.id == "a1" })
        XCTAssertEqual(artist.name, "Điệp")
        XCTAssertEqual(artist.sortName, "Zed")
        XCTAssertEqual(artist.artworkURL, artworkURL)
        XCTAssertEqual(artist.trackIDs, ["t1", "t2"])
        XCTAssertNil(artists.first { $0.id == "a2" }?.artworkURL)

        let composers = try await store.libraryEntities(.composers)
        let genres = try await store.libraryEntities(.genres)
        XCTAssertEqual(composers.map(\.id), ["c1"])
        XCTAssertEqual(genres.map(\.name), ["Rock"])
        let composerTracks = try await store.libraryTracks(kind: .composers, entityID: "c1")
        let genreTracks = try await store.libraryTracks(kind: .genres, entityID: "g1")
        XCTAssertEqual(composerTracks.map(\.id), ["t1"])
        XCTAssertEqual(Set(genreTracks.map(\.id)), ["t1", "t2"])
    }

    func testEntityDetailsScopePlaybackAndKeepCompleteAlbums() async throws {
        try insertTrack("guest", album: "al1", audio: false, analysis: nil)
        try insertTrack("orphan", album: "", audio: false, analysis: nil)
        try insertTrack("staged", album: "staged-album", audio: false, analysis: nil)
        try store.database.execute("INSERT INTO sync_plans VALUES ('staging', 'desk', '{}', 'staging', 0)")
        let members = """
            "artists":[{"id":"a1","name":"Alex"},{"id":"a1","name":"Alex"}],
            "composers":[{"id":"c1","name":"Alex"}],"genres":[{"id":"g1","name":"Rock"}]
            """
        let albumOne = "{\"album\":{\"title\":\"First\",\"sort_title\":\"Zulu\"},\(members)}"
        try store.database.execute("UPDATE sync_tracks SET rawJson = ?, discNumber = 2 WHERE trackId = 't1'", .text(albumOne))
        try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't2'", .text(albumOne))
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = '{"album":{"title":"First"},
                "artists":[{"id":"a2","name":"Alex"}],"composers":[{"id":"c2","name":"Alex"}],
                "genres":[{"id":"g2","name":"Rock"}]}' WHERE trackId = 'guest'
            """)
        try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't3'",
                                   .text("{\"album\":{\"title\":\"Second\",\"sort_title\":\"Álpha\"},\(members)}"))
        try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 'orphan'",
                                   .text("{\(members)}"))
        try store.database.execute("UPDATE sync_tracks SET planId = 'staging', rawJson = ? WHERE trackId = 'staged'",
                                   .text("{\"album\":{\"title\":\"Staged\"},\(members)}"))

        let entities: [(LibraryEntityKind, String)] = [(.artists, "a1"), (.composers, "c1"), (.genres, "g1")]
        for (kind, id) in entities {
            let loaded = try await store.libraryEntityDetails(kind: kind, id: id)
            let details = try XCTUnwrap(loaded)
            XCTAssertEqual(details.entity.id, id)
            XCTAssertEqual(details.albums.map(\.id), ["al2", "al1"])
            XCTAssertEqual(details.trackIDs, ["t3", "t2", "t1"])
            XCTAssertEqual(details.albums.last?.tracks.map(\.id), ["guest", "t2", "t1"])
        }

        let namesake = try await store.libraryEntityDetails(kind: .artists, id: "a2")
        XCTAssertEqual(namesake?.trackIDs, ["guest"])
        let missing = try await store.libraryEntityDetails(kind: .artists, id: "removed")
        XCTAssertNil(missing)
    }

    func testEntityIndexUsesSortNamesAndFollowsFilteredRows() async throws {
        let rows = [
            LibraryEntity(id: "one", name: "Điệp"),
            LibraryEntity(id: "two", name: "The Điệp Band", sortName: "Band", dateAdded: "2026-12-01"),
            LibraryEntity(id: "three", name: "99 Songs", dateAdded: "2026-11-01")
        ]
        let all = try await LibraryEntityResults.make(from: rows, query: "", sort: .name, ascending: true)
        XCTAssertEqual(all.indexEntries.map(\.label), ["B", "D", "#"])
        let filtered = try await LibraryEntityResults.make(from: rows, query: " diep ", sort: .name, ascending: false)
        XCTAssertEqual(filtered.rows.map(\.id), ["one", "two"])
        XCTAssertEqual(filtered.indexEntries.map(\.targetID), ["one", "two"])
        let newest = try await LibraryEntityResults.make(from: rows, query: "", sort: .dateAdded, ascending: false)
        XCTAssertEqual(newest.rows.map(\.id), ["two", "three", "one"])
        XCTAssertTrue(newest.indexEntries.isEmpty)
    }

    private func restoreLegacyPlaylistSchema(version: Int) throws {
        let database = store.database
        if version < 7 {
            try database.execute("ALTER TABLE playlist_edits DROP COLUMN previousTrackId")
            try database.execute("ALTER TABLE playlist_edits DROP COLUMN nextTrackId")
        }
        guard version < 6 else {
            try database.setUserVersion(version)
            return
        }
        try database.execute("DROP VIEW favorite_tracks")
        try database.execute("""
            CREATE TABLE playlist_additions(playlistId TEXT NOT NULL, trackId TEXT NOT NULL,
                mutationId TEXT NOT NULL UNIQUE, updatedAt INTEGER NOT NULL, acknowledged INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(playlistId, trackId))
            """)
        try database.execute("""
            INSERT INTO playlist_additions
            SELECT playlistId, trackId, mutationId, updatedAt, acknowledged FROM playlist_edits WHERE isMember = 1
            """)
        if version < 5 {
            try database.execute("DROP TABLE playlist_edits")
        } else {
            try database.execute("DROP INDEX playlist_edits_membership")
            try database.execute("ALTER TABLE playlist_edits DROP COLUMN isMember")
            try database.execute("ALTER TABLE playlist_edits DROP COLUMN trackId")
        }
        if version < 4 {
            try database.execute("DROP TABLE local_playlists")
        }
        try database.setUserVersion(version)
    }

    func testAlbumAdditionsPersistInOrderAndFollowReconciliationResults() async throws {
        try store.database.execute("""
            INSERT INTO sync_playlists VALUES
                ('plan', 'mix', 'Mix', '["t2"]', '{}'),
                ('plan', 'smart', 'Smart', '[]', '{"playlist":{"is_smart":true}}')
            """)
        try store.database.execute("UPDATE sync_tracks SET rawJson = '{\"is_favorite\":true}' WHERE trackId = 't2'")

        try await store.addTracksToPlaylist(["t2", "t3", "t1", "t3", "missing"], playlistID: "mix")
        try await store.addTracksToPlaylist(["t1", "t2"], playlistID: LibraryPlaylist.favoritesID)
        do {
            try await store.addTracksToPlaylist(["t1"], playlistID: "smart")
            XCTFail("Smart playlists are read-only")
        } catch LibraryStoreError.playlistUnavailable {}

        let reopened = try IOSLibrarySyncStore(filesDirectory: directory)
        let pending = try await reopened.pendingPlaylistMutations()
        XCTAssertEqual(pending.map(\.playlistId), ["mix", "mix", LibraryPlaylist.favoritesID])
        XCTAssertEqual(pending.compactMap(\.payload.trackId), ["t3", "t1", "t1"])
        XCTAssertEqual(pending.map(\.operation), [.addTrack, .addTrack, .setFavorite])
        var playlists = try await reopened.libraryPlaylists()
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.trackIDs, ["t2", "t3", "t1"])
        XCTAssertEqual(Set(playlists.first?.trackIDs ?? []), ["t1", "t2"])
        XCTAssertEqual(playlists.first { $0.id == "smart" }?.isSmart, true)

        let first = try XCTUnwrap(pending.first)
        let second = try XCTUnwrap(pending.dropFirst().first)
        try await reopened.acknowledgePlaylistMutations(results: [
            PlaylistMutationResult(mutationId: first.mutationId, status: .applied),
            PlaylistMutationResult(mutationId: second.mutationId, status: .rejected)
        ])
        let remaining = try await reopened.pendingPlaylistMutations()
        XCTAssertEqual(remaining.map(\.mutationId), pending.suffix(1).map(\.mutationId))
        playlists = try await reopened.libraryPlaylists()
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.trackIDs, ["t2", "t3"])

        _ = try await reopened.activate(planId: "plan")
        playlists = try await reopened.libraryPlaylists()
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.trackIDs, ["t2"])
        XCTAssertEqual(Set(playlists.first?.trackIDs ?? []), ["t1", "t2"])
        try reopened.clearAll()
        let cleared = try await reopened.pendingPlaylistMutations()
        XCTAssertTrue(cleared.isEmpty)
    }

    func testPlaylistsKeepSyncedOrderAndDeriveFavoritesFromActiveTracks() async throws {
        let database = store.database
        try database.execute("INSERT INTO sync_plans VALUES('staging', 'desk', '{}', 'staging', 0)")
        try database.execute("""
            UPDATE sync_tracks SET planId = 'staging', rawJson = '{"is_favorite":true}' WHERE trackId = 't3'
            """)
        try database.execute("""
            UPDATE sync_tracks SET rawJson = '{"is_favorite":true,"duration":37}', syncOrder = 2, artworkKey = 'song'
            WHERE trackId = 't1'
            """)
        try database.execute("""
            UPDATE sync_tracks SET rawJson = '{"is_favorite":true,"duration":-9}', syncOrder = 1
            WHERE trackId = 't2'
            """)
        try database.execute("""
            INSERT INTO sync_playlists VALUES
                ('plan', 'favorites', 'Favorites', '["t3"]', '{"playlist":{"artwork_key":"cover"}}'),
                ('plan', 'mix', 'Mix', '["t1","t3","missing","t2","t1"]', '{}'),
                ('plan', 'empty', 'Empty', '[]', '{}'),
                ('staging', 'hidden', 'Hidden', '["t3"]', '{}')
            """)
        let playlistCover = directory.appendingPathComponent("\(IOSLibrarySyncStore.assetsDirectory)/cover")
        let trackCover = directory.appendingPathComponent("\(IOSLibrarySyncStore.assetsDirectory)/song")
        for (key, url) in [("cover", playlistCover), ("song", trackCover)] {
            let relative = "\(IOSLibrarySyncStore.assetsDirectory)/\(key)"
            try Data([0]).write(to: url)
            try database.execute("INSERT INTO sync_assets VALUES('plan', ?, 'artwork', ?, 1, ?)",
                                 .text("artwork:\(key)"), .text(key), .text(relative))
        }

        let playlists = try await store.libraryPlaylists()
        XCTAssertEqual(playlists.map(\.id), ["favorites", "empty", "mix"])
        let favorites = try XCTUnwrap(playlists.first)
        XCTAssertEqual(favorites.trackIDs, ["t2", "t1"])
        XCTAssertEqual(favorites.artworkURLs, [playlistCover])
        XCTAssertEqual(playlists.first { $0.id == "empty" }?.trackIDs, [])
        let mix = try XCTUnwrap(playlists.last)
        XCTAssertEqual(mix.trackIDs, ["t1", "t2"])
        XCTAssertEqual(mix.duration, 37)
        XCTAssertEqual(mix.artworkURLs, [trackCover])

        try store.clearAll()
        let cleared = try await store.libraryPlaylists()
        XCTAssertEqual(cleared.map(\.id), ["favorites"])
        XCTAssertTrue(cleared.first?.tracks.isEmpty == true)
    }

    func testCreatedPlaylistAndArtworkSurviveReopenUntilSnapshotActivates() async throws {
        // Reopen a version 3 mirror with its existing tracks and membership queue.
        try await store.addTracksToPlaylist(["t2"], playlistID: LibraryPlaylist.favoritesID)
        try restoreLegacyPlaylistSchema(version: 3)
        store = try IOSLibrarySyncStore(filesDirectory: directory)
        let artwork = Data([1, 2, 3])
        let id = try await store.createPlaylist(name: "  Road Trip  ", artwork: artwork)
        try await store.addTracksToPlaylist(["t1"], playlistID: id)

        let reopened = try IOSLibrarySyncStore(filesDirectory: directory)
        let pending = try await reopened.pendingPlaylistMutations()
        let edits = pending.filter { $0.playlistId == id }
        XCTAssertEqual(edits.map(\.operation), [.create, .setArtwork, .addTrack])
        XCTAssertTrue(pending.contains { $0.operation == .setFavorite })
        XCTAssertEqual(edits.first?.payload.name, "Road Trip")
        let hash = try XCTUnwrap(edits[1].payload.artworkSha256)
        let staged = try await reopened.stagedPlaylistArtwork(sha256: hash)
        let path = try XCTUnwrap(staged?.relativePath)
        let url = directory.appendingPathComponent(path)
        XCTAssertEqual(try Data(contentsOf: url), artwork)

        try await reopened.acknowledgePlaylistMutations(results: edits.map {
            PlaylistMutationResult(mutationId: $0.mutationId, status: .applied)
        })
        var playlists = try await reopened.libraryPlaylists()
        XCTAssertEqual(playlists.first { $0.id == id }?.trackIDs, ["t1"])
        XCTAssertEqual(playlists.first { $0.id == id }?.customArtworkURL, url)
        let remaining = try await reopened.pendingPlaylistMutations()
        XCTAssertEqual(remaining.map(\.operation), [.setFavorite])

        try reopened.database.execute("INSERT INTO sync_playlists VALUES ('plan', ?, 'Road Trip', '[\"t1\"]', '{}')", .text(id))
        _ = try await reopened.activate(planId: "plan")
        playlists = try await reopened.libraryPlaylists()
        XCTAssertEqual(playlists.filter { $0.id == id }.map(\.trackIDs), [["t1"]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testBlankAndRejectedPlaylistCreations() async throws {
        do {
            _ = try await store.createPlaylist(name: " \n ", artwork: nil)
            XCTFail("Whitespace must not create a playlist")
        } catch LibraryStoreError.invalidPlaylistName {}

        try store.database.execute("UPDATE sync_plans SET active = 0")
        let rejected = try await store.createPlaylist(name: "Offline", artwork: nil)
        let outOfScope = try await store.createPlaylist(name: "Other scope", artwork: nil)
        let pending = try await store.pendingPlaylistMutations()
        XCTAssertEqual(pending.count, 2)
        try await store.acknowledgePlaylistMutations(results: pending.map {
            PlaylistMutationResult(mutationId: $0.mutationId, status: $0.playlistId == rejected ? .rejected : .scopeConflict)
        })
        let remaining = try await store.pendingPlaylistMutations()
        let playlists = try await store.libraryPlaylists()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(playlists.first { $0.id == rejected }?.syncFailed, true)
        XCTAssertFalse(playlists.contains { $0.id == outOfScope })
    }

    func testPlaylistUpdatePreservesDescriptionAndProjectsLatestArtworkUntilSnapshot() async throws {
        try restoreLegacyPlaylistSchema(version: 4)
        try store.database.execute("""
            INSERT INTO sync_playlists VALUES ('plan', 'mix', 'Mix', '["t1"]', '{"playlist":{"description":"Liner notes"}}')
            """)
        store = try IOSLibrarySyncStore(filesDirectory: directory)
        let artwork = Data([4, 5, 6])
        try await store.updatePlaylist(id: "mix", name: "  Night Mix  ", artwork: artwork, clearArtwork: false)
        try await store.updatePlaylist(id: "mix", name: nil, artwork: nil, clearArtwork: true)

        let reopened = try IOSLibrarySyncStore(filesDirectory: directory)
        let edits = try await reopened.pendingPlaylistMutations()
        XCTAssertEqual(edits.map(\.operation), [.update, .setArtwork, .removeArtwork])
        let rename = try XCTUnwrap(edits.first)
        let replacement = try XCTUnwrap(edits.first { $0.operation == .setArtwork })
        let removal = try XCTUnwrap(edits.last)
        XCTAssertEqual(rename.payload.name, "Night Mix")
        XCTAssertEqual(rename.payload.description_, "Liner notes")
        let staged = try await reopened.stagedPlaylistArtwork(sha256: try XCTUnwrap(replacement.payload.artworkSha256))
        let stagedURL = directory.appendingPathComponent(try XCTUnwrap(staged?.relativePath))
        XCTAssertEqual(try Data(contentsOf: stagedURL), artwork)

        var playlists = try await reopened.libraryPlaylists()
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.name, "Night Mix")
        XCTAssertNil(playlists.first { $0.id == "mix" }?.customArtworkURL)
        try await reopened.acknowledgePlaylistMutations(results: [
            PlaylistMutationResult(mutationId: rename.mutationId, status: .applied),
            PlaylistMutationResult(mutationId: replacement.mutationId, status: .duplicate),
            PlaylistMutationResult(mutationId: removal.mutationId, status: .rejected)
        ])
        playlists = try await reopened.libraryPlaylists()
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.name, "Night Mix")
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.customArtworkURL, stagedURL)
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.trackIDs, ["t1"])

        try reopened.database.execute("UPDATE sync_playlists SET name = 'Night Mix' WHERE playlistId = 'mix'")
        _ = try await reopened.activate(planId: "plan")
        playlists = try await reopened.libraryPlaylists()
        XCTAssertEqual(playlists.first { $0.id == "mix" }?.name, "Night Mix")
        XCTAssertNil(playlists.first { $0.id == "mix" }?.customArtworkURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedURL.path))
    }

    func testPlaylistDeletionAndEditingRestrictions() async throws {
        let favorites = LibraryPlaylist.favoritesID
        try store.database.execute("""
            INSERT INTO sync_playlists VALUES ('plan', 'smart', 'Smart', '[]', '{"playlist":{"is_smart":true}}')
            """)
        do {
            try await store.updatePlaylist(id: favorites, name: "Rename", artwork: nil, clearArtwork: false)
            XCTFail("Favorites can only edit its cover")
        } catch LibraryStoreError.playlistUnavailable {}
        do {
            try await store.deletePlaylist(id: favorites)
            XCTFail("Favorites cannot be deleted")
        } catch LibraryStoreError.playlistUnavailable {}
        do {
            try await store.updatePlaylist(id: "smart", name: nil, artwork: Data([1]), clearArtwork: false)
            XCTFail("Smart playlists are read-only")
        } catch LibraryStoreError.playlistUnavailable {}
        try await store.updatePlaylist(id: favorites, name: nil, artwork: Data([1]), clearArtwork: false)

        let id = try await store.createPlaylist(name: "New", artwork: nil)
        try await store.deletePlaylist(id: id)
        var playlists = try await store.libraryPlaylists()
        XCTAssertNotNil(playlists.first { $0.id == favorites }?.customArtworkURL)
        XCTAssertFalse(playlists.contains { $0.id == id })
        var mutations = try await store.pendingPlaylistMutations()
        XCTAssertEqual(mutations.filter { $0.playlistId == id }.map(\.operation), [.create, .delete_])
        let rejectedDelete = try XCTUnwrap(mutations.first { $0.operation == .delete_ })
        try await store.acknowledgePlaylistMutations(results: [
            PlaylistMutationResult(mutationId: rejectedDelete.mutationId, status: .scopeConflict)
        ])
        playlists = try await store.libraryPlaylists()
        XCTAssertTrue(playlists.contains { $0.id == id })

        try await store.deletePlaylist(id: id)
        mutations = try await store.pendingPlaylistMutations()
        try await store.acknowledgePlaylistMutations(results: mutations.map {
            PlaylistMutationResult(mutationId: $0.mutationId, status: .applied)
        })
        _ = try await store.activate(planId: "plan")
        playlists = try await store.libraryPlaylists()
        XCTAssertFalse(playlists.contains { $0.id == id })
    }

    func testAlbumsUseActiveSnapshotMetadataAndDiscOrder() async throws {
        try store.database.execute("INSERT INTO sync_plans VALUES('staging', 'desk', '{}', 'staging', 0)")
        try store.database.execute("UPDATE sync_tracks SET planId = 'staging' WHERE trackId = 't3'")
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = ?, discNumber = 0, createdAt = '2020-05-02' WHERE trackId = 't1'
            """, .text(#"{"album":{"id":"al1","title":"Đi xa","release_date":"2018-02","copyright":"© 2018 Label"},"duration":-9}"#))
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = ?, trackNumber = 8, createdAt = '2020-05-01' WHERE trackId = 't2'
            """, .text("""
            {"album":{"id":"al1","title":"Đi xa","sort_title":"Đi xa","artwork_key":"cover"},
             "album_artists":[{"name":"Ngô Lan Hương","sort_name":"Hương"}],
             "artists":[{"name":"Earth, Wind & Fire"},{"name":"Guest"}],"duration":"283"}
            """))
        try store.database.execute("UPDATE sync_tracks SET trackNumber = 0, artists = 'Artist, Guest' WHERE trackId = 't1'")
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = '{"album":{"id":"al2","title":"Staged"}}' WHERE trackId = 't3'
            """)
        let relative = "\(IOSLibrarySyncStore.assetsDirectory)/cover"
        try Data([0]).write(to: directory.appendingPathComponent(relative))
        try store.database.execute("""
            INSERT INTO sync_assets VALUES('plan', 'artwork:cover', 'artwork', 'cover', 1, ?)
            """, .text(relative))

        let albums = try await store.libraryAlbums()
        XCTAssertEqual(albums.map(\.id), ["al1"])
        let album = try XCTUnwrap(albums.first)
        XCTAssertEqual(album.title, "Đi xa")
        XCTAssertEqual(album.artist, "Ngô Lan Hương")
        XCTAssertEqual(album.sortArtist, "Hương")
        XCTAssertEqual(album.year, 2018)
        XCTAssertEqual(album.dateAdded, "2020-05-01")
        XCTAssertEqual(album.artworkURL, directory.appendingPathComponent(relative))
        XCTAssertEqual(album.tracks.map(\.id), ["t2", "t1"])
        XCTAssertEqual(album.copyright, "© 2018 Label")
        XCTAssertEqual(album.duration, 283)
        XCTAssertEqual(album.tracks.map(\.lyricsArtist), ["Earth, Wind & Fire", "Artist"])
        XCTAssertEqual(album.tracks.enumerated().map { $0.element.displayNumber(at: $0.offset) }, [8, 2])

        try store.clearAll()
        let cleared = try await store.libraryAlbums()
        XCTAssertTrue(cleared.isEmpty)
    }

    func testAlbumDurationUsesHoursOnlyWhenNeeded() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(LibraryAlbum.durationText(0, locale: locale), "0:00")
        XCTAssertEqual(LibraryAlbum.durationText(283, locale: locale), "4:43")
        XCTAssertEqual(LibraryAlbum.durationText(3600, locale: locale), "1:00:00")
    }

    func testTrackInfoReadsActiveMetadataWithoutRequiringAudio() async throws {
        try store.database.execute("""
            UPDATE sync_tracks SET rawJson = ?, playCount = 3 WHERE trackId = 't3'
            """, .text("""
            {"raw_album_artist_names":" Album Artist ","duration":283,"format":"flac","copyright":"© Label",
             "bitrate":900,"sample_rate":44100,"bit_depth":16,"bpm":120}
            """))
        let loaded = try await store.libraryTrackInfo(trackID: "t3")
        let info = try XCTUnwrap(loaded)
        XCTAssertEqual(info.title, "Song t3")
        XCTAssertEqual(info.subtitle, "Album Artist · Album")
        XCTAssertEqual(info.quality, .lossless)
        XCTAssertTrue(info.fields.contains { $0.value == .duration(283) })
        XCTAssertTrue(info.fields.contains { $0.value == .text("FLAC") })
        XCTAssertTrue(info.fields.contains { $0.value == .text("© Label") })
        XCTAssertTrue(info.fields.contains { $0.value == .number(3) })
        let locale = Locale(identifier: "en_US")
        let displayedValues = Set(info.fields.map { $0.value.formatted(locale: locale) })
        XCTAssertTrue(displayedValues.isSuperset(of: ["900 kbps", "44.1 kHz", "16-bit", "120 BPM"]))

        try store.database.execute("""
            UPDATE sync_tracks SET album = '', rawJson = '{"format":"mp3"}' WHERE trackId = 't3'
            """)
        let fallback = try await store.libraryTrackInfo(trackID: "t3")
        XCTAssertEqual(fallback?.subtitle, "Artist")
        XCTAssertEqual(fallback?.quality, .lossy)

        try store.database.execute("UPDATE sync_plans SET active = 0")
        let inactive = try await store.libraryTrackInfo(trackID: "t3")
        XCTAssertNil(inactive)
    }

    func testAlbumResultsFilterAndIndexTheDisplayedOrder() async throws {
        let albums = [
            LibraryAlbum(id: "number", title: "99 Songs", artist: "Another Artist", sortTitle: "99 Songs",
                         sortArtist: "Another Artist", year: 2024, dateAdded: "2025", artworkURL: nil,
                         tracks: [.init(id: "t3", title: "Song 3", artists: "Another Artist")]),
            LibraryAlbum(id: "letter", title: "Đi xa", artist: "Ngô Lan Hương", sortTitle: "Đi xa",
                         sortArtist: "Hương", year: 2018, dateAdded: "2026", artworkURL: nil,
                         tracks: [.init(id: "t2", title: "Song 2", artists: "Ngô Lan Hương"),
                                  .init(id: "t1", title: "Song 1", artists: "Ngô Lan Hương")])
        ]

        let byName = try await LibraryAlbumResults.make(from: albums, query: "", sort: .name, ascending: true)
        XCTAssertEqual(byName.trackIDs, ["t2", "t1", "t3"])
        XCTAssertEqual(byName.indexEntries(columns: 1).map(\.label), ["D", "#"])
        XCTAssertEqual(byName.indexEntries(columns: 1).map(\.targetID), ["letter", "number"])
        XCTAssertEqual(byName.indexEntries(columns: 2).map(\.targetID), ["letter", "letter"])

        let byArtist = try await LibraryAlbumResults.make(from: albums, query: "ngo lan huong", sort: .artist,
                                                          ascending: true)
        XCTAssertEqual(byArtist.trackIDs, ["t2", "t1"])
        XCTAssertEqual(byArtist.indexEntries(columns: 2).map(\.label), ["H"])

        let byYear = try await LibraryAlbumResults.make(from: albums, query: "", sort: .year, ascending: false)
        XCTAssertEqual(byYear.trackIDs, ["t3", "t2", "t1"])
        XCTAssertTrue(byYear.indexEntries(columns: 2).isEmpty)
    }

    func testLastFmUsesFirstStructuredArtistWithoutSplittingItsName() throws {
        try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't1'", .text("""
            {"title":"Song", "artists":[{"name":"Earth, Wind & Fire"},{"name":"Guest"}],
            "album_artists":[{"name":"First Band"},{"name":"Second Band"}]}
            """))
        let track = try XCTUnwrap(store.playbackItem(trackID: "t1")?.lastFmTrack)
        XCTAssertEqual(track, LastFmTrack(id: "t1", title: "Song", artist: "Earth, Wind & Fire", album: "Album",
                                          albumArtist: "First Band", number: 1))
    }

    func testLastFmTrackLookupMatchesPlaybackAndDoesNotRequireAudio() async throws {
        try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't1'", .text("""
            {"title":"Song", "artists":[{"name":"Earth, Wind & Fire"},{"name":"Guest"}],
            "album_artists":[{"name":"First Band"}]}
            """))
        let playing = try XCTUnwrap(store.playbackItem(trackID: "t1")?.lastFmTrack)
        let lookedUp = try await store.lastFmTrack(trackID: "t1")
        XCTAssertEqual(lookedUp, playing)
        try store.database.execute("DELETE FROM sync_assets WHERE assetId = 'audio:t1'")
        XCTAssertNil(try store.playbackItem(trackID: "t1"))
        let undownloaded = try await store.lastFmTrack(trackID: "t1")
        XCTAssertEqual(undownloaded, playing)
        let missing = try await store.lastFmTrack(trackID: "missing")
        XCTAssertNil(missing)
    }

    func testResolvesAudioQualityFromSyncedMetadata() async throws {
        let cases: [(String, PlaybackItem.AudioQuality.Tier?)] = [
            (#"{"format":"flac","bit_depth":16,"sample_rate":48000}"#, .lossless),
            (#"{"format":"flac","sample_rate":96000}"#, .hiRes),
            (#"{"format":"dsf"}"#, .dsd),
            (#"{"format":"mp3","sample_rate":96000}"#, .lossy),
            (#"{"format":"m4a","codec":"AAC"}"#, .lossy),
            (#"{"format":"mp4"}"#, nil),
            ("{}", nil),
        ]
        for (document, tier) in cases {
            try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't1'", .text(document))
            let info = try await store.libraryTrackInfo(trackID: "t1")
            XCTAssertEqual(info?.quality, tier, document)
            XCTAssertEqual(try store.playbackItem(trackID: "t1")?.audioQuality?.tier,
                           tier == .lossy ? nil : tier, document)
        }

        let alac = #"{"format":"M4A","codec":" alac ","bit_depth":"24","sample_rate":44100}"#
        try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't1'", .text(alac))
        let quality = try XCTUnwrap(store.playbackItem(trackID: "t1")?.audioQuality)
        XCTAssertEqual(quality.tier, .hiRes)
        XCTAssertEqual(quality.sampleRate, 44_100)
        XCTAssertEqual(quality.bitDepth, 24)
        XCTAssertEqual(quality.codec, "ALAC")
    }

    func testListeningWritesAreIdempotentAndAggregated() throws {
        let start = Int64(Date(timeIntervalSince1970: 1_790_000_000).timeIntervalSince1970 * 1000)
        let attempt = PlaybackAttempt(id: "a1", sourceDeviceId: "phone", trackId: "t1", startedAt: start, endedAt: 0,
                                      startPositionMs: 0, listenedSeconds: 0, endReason: nil)
        let session = ListeningSession(id: "s1", sourceDeviceId: "phone", trackId: "t1", startedAt: start,
                                       endedAt: start + 60_000, listenedSeconds: 60, qualifiedPlay: true)
        for _ in 0..<2 {
            try store.recordListening(ListeningWriteAttemptStarted(value: attempt))
            try store.recordListening(ListeningWriteSession(value: session))
            try store.recordListening(ListeningWriteAttemptFinished(value: attempt.doCopy(
                id: "a1", sourceDeviceId: "phone", trackId: "t1", startedAt: start, endedAt: start + 60_000,
                startPositionMs: 0, listenedSeconds: 60, endReason: .completed)))
        }
        try store.recordListening(ListeningWriteQualifiedPlay(sourceDeviceId: "phone", trackId: "t1", occurredAt: start))

        let date = localDate(start)
        let daily = try store.database.query("SELECT * FROM daily_track_listening_stats WHERE trackId = 't1'")
        XCTAssertEqual(daily.count, 1)
        XCTAssertEqual(daily.first?["localDate"]?.string, date)
        XCTAssertEqual(daily.first?["listenedSeconds"]?.int, 60)
        XCTAssertEqual(daily.first?["playCount"]?.int, 1)
        let attempts = try store.database.query("SELECT * FROM daily_playback_attempt_stats")
        XCTAssertEqual(attempts.first?["attempts"]?.int, 1)
        XCTAssertEqual(attempts.first?["completed"]?.int, 1)
        XCTAssertEqual(attempts.first?["listenedSeconds"]?.int, 60)
        let playCount = try store.database.query("SELECT playCount FROM sync_tracks WHERE trackId = 't1'")
        XCTAssertEqual(playCount.first?["playCount"]?.int, 1)

        // Recorded while the device clock was set two years ahead: kept locally, never sent.
        let future = Int64((Date().timeIntervalSince1970 + 2 * 365 * 24 * 60 * 60) * 1000)
        try store.recordListening(ListeningWriteSession(value: ListeningSession(
            id: "future", sourceDeviceId: "phone", trackId: "t1", startedAt: future, endedAt: future + 60_000,
            listenedSeconds: 60, qualifiedPlay: false)))
        let ahead = PlaybackAttempt(id: "ahead", sourceDeviceId: "phone", trackId: "t1", startedAt: future, endedAt: 0,
                                    startPositionMs: 0, listenedSeconds: 0, endReason: nil)
        try store.recordListening(ListeningWriteAttemptStarted(value: ahead))
        try store.recordListening(ListeningWriteAttemptFinished(value: ahead.doCopy(
            id: "ahead", sourceDeviceId: "phone", trackId: "t1", startedAt: future, endedAt: future + 60_000,
            startPositionMs: 0, listenedSeconds: 60, endReason: .completed)))

        let snapshot = try awaitSnapshot()
        XCTAssertEqual(snapshot.sessions.map(\.id), ["s1"])
        XCTAssertEqual(snapshot.attempts.map(\.id), ["a1"])
        XCTAssertEqual(snapshot.attempts.first?.endReason, .completed)
        XCTAssertEqual(try store.database.query("SELECT id FROM listening_sessions WHERE id = 'future'").count, 1)
    }

    func testRecoveryStopsOpenAttemptsAndDropsOldHistory() throws {
        let old = PlaybackAttempt(id: "old", sourceDeviceId: "phone", trackId: "t1", startedAt: 1_000, endedAt: 2_000,
                                  startPositionMs: 0, listenedSeconds: 1, endReason: nil)
        try store.recordListening(ListeningWriteAttemptStarted(value: old))
        try store.recoverListening(now: 5_000, before: 0)
        let recovered = try store.database.query("SELECT endReason, endedAt FROM playback_attempts WHERE id = 'old'")
        XCTAssertEqual(recovered.first?["endReason"]?.string, "stopped")
        XCTAssertEqual(recovered.first?["endedAt"]?.int64, 5_000)

        try store.recoverListening(now: 10_000, before: 6_000)
        XCTAssertTrue(try store.database.query("SELECT id FROM playback_attempts").isEmpty)
    }

    func testSplitsListeningAcrossMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let midnight = Int64(try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 2)))
            .timeIntervalSince1970 * 1000)
        let parts = splitListeningByDate(startedAt: midnight - 30_000, endedAt: midnight + 90_000, seconds: 120,
                                         calendar: calendar)
        XCTAssertEqual(parts.map(\.0), ["2026-12-01", "2026-12-02"])
        XCTAssertEqual(parts.map(\.1), [30, 90])
    }

    // MARK: Fixtures

    private func writeSilentTrack(seconds: Int, relativePath: String) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let frames = AVAudioFrameCount(seconds * 44_100)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let file = try AVAudioFile(forWriting: directory.appendingPathComponent(relativePath), settings: format.settings)
        try file.write(from: buffer)
    }

    private func insertTrack(_ id: String, album: String, audio: Bool, analysis: String?) throws {
        let raw = """
            {"id": "\(id)", "title": "Song \(id)", "duration": 215, "album_artists": [{"id": "aa", "name": "Album Artist"}]}
            """
        try store.database.execute("""
            INSERT INTO sync_tracks(planId, trackId, title, artists, album, albumId, artworkKey, playCount, createdAt,
                discNumber, trackNumber, syncOrder, rawJson)
            VALUES('plan', ?, ?, 'Artist', 'Album', ?, NULL, 0, '2026-12-01', 1, 1, 0, ?)
            """, .text(id), .text("Song \(id)"), .text(album), .text(raw))
        if audio {
            let relative = "\(IOSLibrarySyncStore.assetsDirectory)/\(id)"
            try Data([0]).write(to: directory.appendingPathComponent(relative))
            try store.database.execute("""
                INSERT INTO sync_assets(planId, assetId, kind, sha256, size, relativePath) VALUES('plan', ?, 'audio', ?, 1, ?)
                """, .text("audio:\(id)"), .text(id), .text(relative))
        }
        if let analysis {
            try store.database.execute("""
                INSERT INTO sync_documents(planId, kind, documentKey, rawJson) VALUES('plan', 'analysis', ?, ?)
                """, .text(id), .text(analysis))
        }
    }

    private func awaitSnapshot() throws -> ListeningSyncSnapshot {
        let expectation = expectation(description: "snapshot")
        var result: ListeningSyncSnapshot?
        let store = store!
        Task {
            result = try? await store.listeningSnapshot(reconciliationId: "r", sinceMs: 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)
        return try XCTUnwrap(result)
    }
}
