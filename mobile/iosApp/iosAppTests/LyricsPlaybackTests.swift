import SharedLogic
import XCTest
@testable import Airmedy

/// Lyrics selection, automatic lookup, persistence and the Swift timeline snapshot.
final class LyricsPlaybackTests: XCTestCase {
    private var directory: URL!
    private var store: IOSLibrarySyncStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        store = try IOSLibrarySyncStore(filesDirectory: directory)
        try store.database.execute(
            "INSERT INTO sync_plans(planId, desktopId, manifestJson, state, active) VALUES('plan', 'desk', '{}', 'active', 1)")
        try insertTrack("t1", raw: #"{"id": "t1", "duration": "215.7", "isrc": " USABC123 ", "artists": [{"name": "Lead"}]}"#)
        try insertTrack("t2", raw: #"{"id": "t2"}"#)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Selection rules

    func testPreferredSourceChoosesBetweenDesktopAndProvider() {
        let desktop = lyric("desktop")
        let provider = lyric("provider")
        XCTAssertIdentical(PlayerLyricsModel.preferredLyric(.desktop, desktop: desktop, provider: provider), desktop)
        XCTAssertIdentical(PlayerLyricsModel.preferredLyric(.autoFetch, desktop: desktop, provider: provider), provider)
        XCTAssertIdentical(PlayerLyricsModel.preferredLyric(.desktop, desktop: nil, provider: provider), provider)
        XCTAssertIdentical(PlayerLyricsModel.preferredLyric(.autoFetch, desktop: desktop, provider: nil), desktop)
    }

    func testAutomaticLookupRunsOnlyWithoutAUsableLyric() {
        let blank = StoredLyrics(desktop: lyric("  "), provider: nil)
        let desktop = StoredLyrics(desktop: lyric("[00:01.00]Hi"), provider: nil)
        XCTAssertFalse(PlayerLyricsModel.needsProviderLyric(.desktop, stored: nil, hasManual: false))
        XCTAssertTrue(PlayerLyricsModel.needsProviderLyric(.desktop, stored: StoredLyrics(), hasManual: false))
        XCTAssertTrue(PlayerLyricsModel.needsProviderLyric(.desktop, stored: blank, hasManual: false))
        XCTAssertFalse(PlayerLyricsModel.needsProviderLyric(.desktop, stored: desktop, hasManual: false))
        XCTAssertTrue(PlayerLyricsModel.needsProviderLyric(.autoFetch, stored: desktop, hasManual: false))
        XCTAssertFalse(PlayerLyricsModel.needsProviderLyric(.autoFetch, stored: desktop, hasManual: true))
        XCTAssertFalse(PlayerLyricsModel.needsProviderLyric(
            .autoFetch, stored: StoredLyrics(desktop: nil, provider: lyric("x")), hasManual: false))
    }

    func testSearchKeepsTheIsrcOnlyForUnchangedTerms() {
        let track = LyricsPluginQuery(title: "Song", artist: "Lead", album: "Album", isrc: "US1", durationSeconds: 200)
        XCTAssertEqual(TrackLyricsService.query(track, title: " Song ", artist: "Lead").isrc, "US1")
        let edited = TrackLyricsService.query(track, title: "Other", artist: "Lead")
        XCTAssertEqual(edited.isrc, "")
        XCTAssertEqual(edited.title, "Other")
        XCTAssertEqual(edited.album, "Album")
        XCTAssertEqual(edited.durationSeconds, 200)
    }

    // MARK: Library mirror

    func testReadsDesktopAndProviderLyricsForActiveTracks() throws {
        try store.database.execute("""
            INSERT INTO sync_documents(planId, kind, documentKey, rawJson) VALUES('plan', 'lyric', 't1', ?)
            """, .text(#"{"content": "[00:01.00]Hi", "source": "embedded", "format": "LRC", "meta": {"credit": "By [A](https://a.example)"}}"#))
        let stored = try XCTUnwrap(store.storedLyrics(trackID: "t1"))
        XCTAssertEqual(stored.desktop?.content, "[00:01.00]Hi")
        XCTAssertEqual(stored.desktop?.format, LyricsFormat.lrc)
        XCTAssertEqual(stored.desktop?.credit, "By [A](https://a.example)")
        XCTAssertNil(stored.provider)
        XCTAssertNil(try store.storedLyrics(trackID: "missing"))
        XCTAssertNil(IOSLibrarySyncStore.desktopLyric(#"{"source": "x"}"#))
        XCTAssertNil(IOSLibrarySyncStore.desktopLyric(#"{"content": "a", "format": "NOPE"}"#)?.format)
    }

    func testLyricsQueryUsesTheFirstArtistIsrcAndWholeSeconds() throws {
        let query = try XCTUnwrap(store.lyricsQuery(trackID: "t1"))
        XCTAssertEqual(query.title, "Song t1")
        XCTAssertEqual(query.artist, "Lead")
        XCTAssertEqual(query.album, "Album")
        XCTAssertEqual(query.isrc, "USABC123")
        XCTAssertEqual(query.durationSeconds, 215)
        let fallback = try XCTUnwrap(store.lyricsQuery(trackID: "t2"))
        XCTAssertEqual(fallback.artist, "First")
        XCTAssertEqual(fallback.durationSeconds, 0)
        XCTAssertNil(try store.lyricsQuery(trackID: "missing"))
    }

    func testProviderLyricsKeepOrReplaceAndFollowTheLibrary() async throws {
        try store.saveProviderLyric(lyric("first", format: .lrc), trackID: "t1", replace: false)
        try store.saveProviderLyric(lyric("second"), trackID: "t1", replace: false)
        XCTAssertEqual(try store.storedLyrics(trackID: "t1")?.provider?.content, "first")
        XCTAssertEqual(try store.storedLyrics(trackID: "t1")?.provider?.format, LyricsFormat.lrc)
        try store.saveProviderLyric(lyric("chosen", credit: "c"), trackID: "t1", replace: true)
        let provider = try XCTUnwrap(store.storedLyrics(trackID: "t1")?.provider)
        XCTAssertEqual(provider.content, "chosen")
        XCTAssertNil(provider.format)
        XCTAssertEqual(provider.credit, "c")

        // A lookup finishing after its track left the library is dropped; a manual choice fails.
        XCTAssertNoThrow(try store.saveProviderLyric(lyric("late"), trackID: "gone", replace: false))
        XCTAssertThrowsError(try store.saveProviderLyric(lyric("late"), trackID: "gone", replace: true))

        // A new snapshot without t1 removes its provider lyric.
        try store.saveProviderLyric(lyric("kept"), trackID: "t2", replace: true)
        try store.database.execute(
            "INSERT INTO sync_plans(planId, desktopId, manifestJson, state, active) VALUES('next', 'desk', '{}', 'active', 0)")
        try store.database.execute("""
            INSERT INTO sync_tracks(planId, trackId, title, artists, album, albumId, artworkKey, playCount, createdAt,
                discNumber, trackNumber, syncOrder, rawJson)
            SELECT 'next', trackId, title, artists, album, albumId, artworkKey, playCount, createdAt, discNumber, trackNumber,
                syncOrder, rawJson FROM sync_tracks WHERE trackId = 't2'
            """)
        try await store.finalize(planId: "next")
        XCTAssertEqual(try store.database.query("SELECT trackId FROM provider_lyrics").compactMap { $0["trackId"]?.string }, ["t2"])

        try store.clearAll()
        XCTAssertTrue(try store.database.query("SELECT trackId FROM provider_lyrics").isEmpty)
    }

    func testVersionOneMirrorGainsProviderLyrics() throws {
        try store.database.execute("DROP TABLE provider_lyrics")
        try store.database.setUserVersion(1)
        store = nil
        store = try IOSLibrarySyncStore(filesDirectory: directory)
        XCTAssertEqual(store.database.userVersion, IOSLibrarySyncStore.schemaVersion)
        XCTAssertEqual(try store.activeTrackCount(), 2)
        try store.saveProviderLyric(lyric("x"), trackID: "t1", replace: true)
        XCTAssertEqual(try store.storedLyrics(trackID: "t1")?.provider?.content, "x")
    }

    // MARK: Lookup and selection

    func testAutomaticLookupStoresTheLyricWithoutReplacingAChoice() async throws {
        let lookup = StubLookup(fetched: RawPluginLyric(format: .lrc, provider: "lrclib", title: "Song", artist: "Lead",
                                                        durationSeconds: 215, content: "[00:01.00]Hi", id: "1",
                                                        credit: "LRCLIB", providerName: "LRCLIB"))
        let service = TrackLyricsService(library: store, lookup: lookup)
        let fetched = try await service.fetch(trackID: "t1")
        XCTAssertEqual(fetched?.source, "lrclib-synced")
        XCTAssertEqual(fetched?.format, LyricsFormat.lrc)
        XCTAssertEqual(fetched?.credit, "LRCLIB")
        XCTAssertEqual(lookup.queries.first?.isrc, "USABC123")

        try await service.select(lyric("chosen"), trackID: "t1")
        let kept = try await service.fetch(trackID: "t1")
        XCTAssertEqual(kept?.content, "chosen")
        let missing = try await service.fetch(trackID: "missing")
        XCTAssertNil(missing)
    }

    @MainActor
    func testModelLooksUpOnceAndShowsAChoiceImmediately() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let lookup = StubLookup(fetched: RawPluginLyric(format: .plainText, provider: "p", title: "", artist: "",
                                                        durationSeconds: 0, content: "found", id: "", credit: "",
                                                        providerName: nil))
        let model = PlayerLyricsModel(service: TrackLyricsService(library: store, lookup: lookup),
                                      preferences: LyricsPreferences(defaults: defaults))
        model.setTrack("t1")
        XCTAssertTrue(model.isLoading)
        try await waitUntil { model.lyric?.content == "found" && !model.isLoading }
        XCTAssertEqual(lookup.queries.count, 1)

        let choice = LyricsSearchResult(id: 0, provider: "p", trackName: "", artistName: "", durationSeconds: 0,
                                        lyric: lyric("manual"))
        try await model.select(choice, trackID: "t1")
        XCTAssertEqual(model.lyric?.content, "manual")
        model.setTrack("t2")
        try await waitUntil { !model.isLoading }
        XCTAssertEqual(lookup.queries.count, 2)
    }

    // MARK: Timeline snapshot

    func testTimedLyricsMirrorTheSharedTimeline() throws {
        let content = "[00:10.00]One\n[00:12.00]Two\n[00:14.00]Three"
        guard case .timed(let timeline) = try PreparedLyrics.prepare(lyric(content, format: .lrc)) else {
            return XCTFail("Expected synced lyrics")
        }
        XCTAssertEqual(timeline.groups.map { $0.lines.map(\.text) }, [["One"], ["Two"], ["Three"]])
        XCTAssertEqual(timeline.groups.map(\.seekTime), [10_000, 12_000, 14_000])
        // Ten silent seconds before the first line form an interlude row.
        XCTAssertEqual(timeline.rows, [.interlude(0), .group(0), .group(1), .group(2)])
        let gap = try XCTUnwrap(timeline.interludes[0])
        XCTAssertTrue(gap.isDotLit(2, at: 9_500))
        XCTAssertFalse(gap.isDotLit(0, at: 1_000))
        XCTAssertEqual(timeline.frame(at: 1_000).focus, .interlude(0))
        XCTAssertEqual(timeline.frame(at: 12_500).focus, .group(1))
        XCTAssertEqual(timeline.frame(at: 12_500).highlighted, [1])
        XCTAssertFalse(timeline.hasAuxiliaryTracks)

        XCTAssertThrowsError(try PreparedLyrics.prepare(lyric("not lyrics", format: .lrc)))
        guard case .plain(let text) = try PreparedLyrics.prepare(lyric("Just words", format: .plainText)) else {
            return XCTFail("Expected plain lyrics")
        }
        XCTAssertEqual(text, "Just words")
    }

    func testRowAppearanceFadesWithDistance() {
        let focused = LyricsRowAppearance(row: .group(2), focus: .group(2), highlighted: true, browsing: false, enhanced: false)
        XCTAssertEqual(focused.opacity, 1)
        XCTAssertEqual(focused.scale, LyricsRowAppearance.activeScale)
        let next = LyricsRowAppearance(row: .group(3), focus: .group(2), highlighted: false, browsing: false, enhanced: true)
        XCTAssertEqual(next.opacity, 0.25)
        XCTAssertEqual(next.blur, 1)
        let interlude = LyricsRowAppearance(row: .interlude(3), focus: .group(2), highlighted: false, browsing: false, enhanced: true)
        XCTAssertEqual(interlude.opacity, 0.25)
        let browsing = LyricsRowAppearance(row: .group(9), focus: .group(2), highlighted: false, browsing: true, enhanced: true)
        XCTAssertEqual(browsing.opacity, 1)
        XCTAssertEqual(browsing.blur, 0)
    }

    func testLineSeekHoldsUntilPlaybackLeavesTheLine() {
        let start = ContinuousClock.now
        let seek = LyricsLineSeek(fromFocus: .group(1), started: start)
        XCTAssertFalse(seek.canFollow(.group(1), at: start + .milliseconds(500)))
        XCTAssertTrue(seek.canFollow(.group(4), at: start + .milliseconds(500)))
        XCTAssertTrue(seek.canFollow(.group(1), at: start + .seconds(1)))
        let clock = LyricsPresentationClock()
        XCTAssertEqual(clock.milliseconds(for: 1_000), 1_000)
        XCTAssertEqual(clock.milliseconds(for: 900), 1_000)
        XCTAssertEqual(clock.milliseconds(for: 500), 500)
    }

    func testCreditKeepsOnlyWebLinks() throws {
        let credit = try XCTUnwrap(LyricsCreditText.parse("![logo](https://x/i.png)[Site](https://a.example) [x](file:///etc)"))
        XCTAssertEqual(String(credit.characters), "Site x")
        XCTAssertEqual(credit.runs.compactMap(\.link), [URL(string: "https://a.example")!])
        XCTAssertNil(LyricsCreditText.parse("  ![logo](https://x/i.png) "))
    }

    // MARK: Helpers

    private func lyric(_ content: String, format: LyricsFormat? = nil, credit: String = "") -> Lyric {
        Lyric(content: content, source: "test", format: format, credit: credit)
    }

    private func insertTrack(_ id: String, raw: String) throws {
        try store.database.execute("""
            INSERT INTO sync_tracks(planId, trackId, title, artists, album, albumId, artworkKey, playCount, createdAt,
                discNumber, trackNumber, syncOrder, rawJson)
            VALUES('plan', ?, ?, 'First, Second', 'Album', 'al', NULL, 0, '2026-12-01', 1, 1, 0, ?)
            """, .text(id), .text("Song \(id)"), .text(raw))
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}

private final class StubLookup: LyricsLookup, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [LyricsPluginQuery] = []
    let fetched: RawPluginLyric?

    init(fetched: RawPluginLyric?) {
        self.fetched = fetched
    }

    var queries: [LyricsPluginQuery] { lock.withLock { recorded } }

    func fetch(_ query: LyricsPluginQuery) async throws -> RawPluginLyric? {
        lock.withLock { recorded.append(query) }
        return fetched
    }

    func search(_ query: LyricsPluginQuery) async throws -> [RawPluginLyric] {
        lock.withLock { recorded.append(query) }
        return fetched.map { [$0] } ?? []
    }
}
