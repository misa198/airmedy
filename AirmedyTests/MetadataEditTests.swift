import AVFoundation
import XCTest
import NativeTagLib
@testable import Airmedy

private actor HeldMetadataWriter: MetadataWriter {
    private(set) var entered = false
    private var blocked = true
    private var rejects = false
    func release(reject: Bool = false) { blocked = false; rejects = reject }
    func read(path: String) async throws -> MetadataRead { try await TagLibMetadataWriter().read(path: path) }
    func write(path: String, fields: MetadataUpdate) async throws {
        entered = true
        while blocked { try await Task.sleep(for: .milliseconds(1)) }
        if rejects { throw CocoaError(.fileWriteNoPermission) }
        try await TagLibMetadataWriter().write(path: path, fields: fields)
    }
}

private actor MetadataAudio: PlaybackAudio {
    private(set) var loaded: String?
    private(set) var enqueued: String?
    private var playhead = 0.0
    func setPosition(_ value: Double) { playhead = value }
    func prepare() {}
    func supportsStereoWidth() -> Bool { true }
    func load(path: String, folder: AccessibleFolder) { loaded = path; playhead = 0 }
    func enqueue(path: String, folder: AccessibleFolder) { enqueued = path }
    func clearEnqueued() { enqueued = nil }
    func setCrossfade(_ seconds: Double) {}
    func beginCrossfade(duration: Double, nextGainDB: Double) { loaded = enqueued; enqueued = nil; playhead = 0 }
    func startPreloaded(nextGainDB: Double) { loaded = enqueued; enqueued = nil }
    func finishCrossfade() {}
    func applyEQ(profile: EQProfile, enabled: Bool, preamp: Double, width: Double) {}
    func preampGain(_ db: Double) {}
    func play() {}
    func pause() {}
    func stop() { loaded = nil; enqueued = nil; playhead = 0 }
    func seek(_ seconds: Double) { playhead = seconds }
    func volume(_ value: Double, muted: Bool) {}
    func position() -> Double { playhead }
    func events() -> AsyncStream<PlaybackEvent> { AsyncStream { $0.finish() } }
    func nowPlaying(track: Track?, state: PlaybackState, position: Double, revision: UInt64) {}
    func close() {}
}

final class MetadataEditTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func copyFixture(_ name: String, to directory: URL) throws -> URL {
        let bundle = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "LibraryFixtures", withExtension: "bundle"))
        let url = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: bundle.appendingPathComponent(name), to: url)
        return url
    }

    private func setTags(_ url: URL, values: [String: String]) throws {
        let handle = try XCTUnwrap(taglib_file_new(url.path))
        defer { taglib_file_free(handle) }
        for (key, value) in values { taglib_property_set(handle, key, value) }
        XCTAssertNotEqual(taglib_file_save(handle), 0)
    }

    func testDatesAndNumbersValidateWithoutYearField() throws {
        var fields = MetadataUpdate()
        for date in ["", "1998", "2024-02", "2024-02-29"] {
            fields.releaseDate = date
            fields.originalDate = "1970-12"
            XCTAssertNoThrow(try fields.validate())
        }
        for date in ["0000", "2023-02-29", "2024-13", "24", "2024-1", "2024-01-32", "2024-01-01T12:00:00Z"] {
            fields.releaseDate = date
            XCTAssertThrowsError(try fields.validate())
        }
        fields.releaseDate = ""
        fields.originalDate = "bad"
        XCTAssertThrowsError(try fields.validate())
        fields.originalDate = ""
        fields.bpm = -1
        XCTAssertThrowsError(try fields.validate())
    }

    func testRoundTripFormatsRetainsUneditedTagsAndClearsDateAliases() async throws {
        let directory = try directory()
        let writer = TagLibMetadataWriter()
        for ext in ["mp3", "flac", "m4a", "wav", "ogg", "opus", "aiff", "aif", "ape", "wv", "dsf", "dff"] {
            let url = try copyFixture("sample." + ext, to: directory)
            try setTags(url, values: ["COPYRIGHT": "Keep copyright", "COMMENT": "Keep comment", "CUSTOMTAG": "Keep custom",
                                      "DATE": "2001", "RELEASEDATE": "2002", "ORIGINALDATE": "1970"])
            let before = try await writer.read(path: url.path)
            var fields = MetadataUpdate(before)
            fields.title = "Edited title"
            fields.artist = "Artist A; Artist B"
            fields.albumArtist = "Album Artist"
            fields.albumTitle = "Edited album"
            fields.genre = "Jazz"
            fields.composer = "Composer"
            fields.releaseDate = "2024-02-29"
            fields.originalDate = "1998-05"
            fields.trackNumber = 3; fields.totalTracks = 12
            fields.discNumber = 1; fields.totalDiscs = 2
            fields.bpm = 123; fields.label = "Label"; fields.isrc = "ISRC123"
            fields.lyrics = "[00:01.00]Updated lyrics"
            let bytes = try Data(contentsOf: url)
            do { try await writer.write(path: url.path, fields: fields) }
            catch MetadataEditError.unsupportedWrite {
                XCTAssertEqual(try Data(contentsOf: url), bytes, ext)
                // DFF without an ID3 chunk can be read but cannot be tagged by TagLib.
                XCTAssertEqual(ext, "dff", "Expected writable format: \(ext)")
                continue
            }
            let after = try await writer.read(path: url.path)
            XCTAssertEqual(MetadataUpdate(after), fields, ext)
            let oldTags = try JSONDecoder().decode([String: [String]].self, from: Data(before.track.otherMetadata.utf8))
            let newTags = try JSONDecoder().decode([String: [String]].self, from: Data(after.track.otherMetadata.utf8))
            for key in ["COPYRIGHT", "COMMENT", "CUSTOMTAG"] { XCTAssertEqual(newTags[key], oldTags[key], "\(ext): \(key)") }
            fields.releaseDate = ""
            fields.originalDate = ""
            fields.lyrics = ""
            try await writer.write(path: url.path, fields: fields)
            let cleared = try await writer.read(path: url.path)
            XCTAssertEqual(cleared.track.releaseDate, "", ext)
            XCTAssertEqual(cleared.track.originalDate, "", ext)
            XCTAssertEqual(cleared.lyrics, "", ext)
        }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix(".airmedy-metadata-") })
    }

    func testArtworkPreservationReplacementAndFailedWritesLeaveOriginalBytes() async throws {
        let directory = try directory()
        let url = try copyFixture("cover.mp3", to: directory)
        let other = try copyFixture("multi.flac", to: directory)
        let writer = TagLibMetadataWriter()
        let before = try await writer.read(path: url.path)
        let image = try XCTUnwrap(before.artwork)
        var fields = MetadataUpdate(before)
        fields.title = "Cover retained"
        try await writer.write(path: url.path, fields: fields)
        let retained = try await writer.read(path: url.path)
        XCTAssertEqual(retained.artwork, image)
        var replacement = MetadataUpdate(try await writer.read(path: other.path))
        replacement.artwork = image
        try await writer.write(path: other.path, fields: replacement)
        let replaced = try await writer.read(path: other.path)
        XCTAssertEqual(replaced.artwork, image)
        let bytes = try Data(contentsOf: url)
        fields.artwork = Data("invalid image".utf8)
        do { try await writer.write(path: url.path, fields: fields); XCTFail("Invalid artwork") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        fields.artwork = nil
        fields.releaseDate = "2023-02-29"
        do { try await writer.write(path: url.path, fields: fields); XCTFail("Invalid date") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        fields.releaseDate = "2024"
        let task = Task { try await writer.write(path: url.path, fields: fields) }
        task.cancel()
        do { try await task.value; XCTFail("Cancelled write") } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let link = directory.appendingPathComponent("link.mp3")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        do { try await writer.write(path: link.path, fields: fields); XCTFail("Symlink write") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        do { try await writer.write(path: url.path, fields: fields); XCTFail("Read-only write") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        do { try await writer.write(path: directory.appendingPathComponent("missing.mp3").path, fields: fields); XCTFail("Missing file") } catch {}
    }

    private func setup(writer: (any MetadataWriter)? = nil, audio: (any PlaybackAudio)? = nil) async throws -> (LibraryService, SQLiteStore, PlaybackService, URL, String) {
        let directory = try directory()
        let url = try copyFixture("sample.flac", to: directory)
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("library.sqlite"))
        let files = NativeLibraryFiles()
        let folder = try await files.select(directory)
        try await store.addFolder(folder, replacing: [])
        let metadata = try await TagLibMetadataWriter().read(path: url.path)
        let value = try LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id)
        try await store.persist(value)
        let playback = PlaybackService(repository: store, audio: audio ?? MetadataAudio(), power: SettingsPower(), notifier: SettingsNotifier())
        try await playback.start()
        let service = LibraryService(repository: store, files: files, extractor: TagLibMetadataExtractor(),
                                     artwork: DiskArtworkCache(directory: directory.appendingPathComponent("artwork")),
                                     identity: MD5LibraryIdentity(), metadataWriter: writer ?? TagLibMetadataWriter(), metadataPlayback: playback)
        try await service.start()
        addTeardownBlock {
            await service.shutdown()
            try await playback.shutdown()
            await store.close()
        }
        return (service, store, playback, directory, value.track.id)
    }

    func testSaveUpdatesRelationshipsSearchAndClearsLyricsPreservingUserData() async throws {
        let (service, store, playback, directory, id) = try await setup()
        let db = try SQLiteConnection(url: directory.appendingPathComponent("library.sqlite"))
        try db.run("UPDATE tracks SET is_favorite=1,play_count=9,created_at='original' WHERE id=?", values: [.text(id)])
        var fields = MetadataUpdate(try await service.metadataForEditing(id: id))
        let oldAlbums = try await store.allAlbums().map(\.id)
        fields.title = "UniqueEditedTitle"
        fields.albumTitle = "New album"
        fields.artist = "New artist"
        fields.albumArtist = "New album artist"
        fields.lyrics = ""
        fields.releaseDate = "2024-06"
        fields.originalDate = "1998"
        try await playback.playTracks([id], start: id)
        try await playback.pause()
        try await playback.seek(1)
        try await service.saveMetadata(id: id, fields: fields)
        let savedTrack = try await store.trackInfo(id: id)
        let track = try XCTUnwrap(savedTrack)
        XCTAssertEqual(track.title, fields.title)
        XCTAssertEqual(track.releaseDate, "2024-06")
        XCTAssertEqual(track.originalDate, "1998")
        let tracks = try await store.playbackTracks(ids: [id])
        XCTAssertEqual(tracks.first?.artists.map(\.name), ["New artist"])
        XCTAssertTrue(track.isFavorite)
        XCTAssertEqual(track.playCount, 9)
        let lyric = try await store.lyrics(for: id)
        XCTAssertNil(lyric.embedded)
        let albums = try await store.allAlbums()
        XCTAssertFalse(albums.contains { oldAlbums.contains($0.id) })
        let hits = try await store.search(SearchQuery(fields.title))
        XCTAssertTrue(hits.contains { $0.type == .track && $0.id == id })
        XCTAssertEqual(try db.rows("SELECT created_at FROM tracks WHERE id=?", values: [.text(id)]).first?["created_at"], .text("original"))
        let state = await playback.snapshot()
        XCTAssertEqual(state.state, .paused)
        XCTAssertEqual(state.current?.title, fields.title)
        XCTAssertEqual(state.position, min(1, Double(track.duration)))
    }

    func testDatabaseFailureReportsCommittedFileAndRetryReconciles() async throws {
        let (service, store, _, directory, id) = try await setup()
        let db = try SQLiteConnection(url: directory.appendingPathComponent("library.sqlite"))
        var fields = MetadataUpdate(try await service.metadataForEditing(id: id))
        fields.title = "Committed file"
        try db.executeScript("CREATE TRIGGER reject_edit BEFORE UPDATE ON tracks BEGIN SELECT RAISE(ABORT,'fixture failure'); END;")
        do { try await service.saveMetadata(id: id, fields: fields); XCTFail("Expected DB failure") }
        catch let failure as MetadataSaveFailure { if case .refresh = failure.stage {} else { XCTFail("Expected refresh stage") } }
        let file = try await service.metadataForEditing(id: id)
        XCTAssertEqual(file.track.title, fields.title)
        let old = try await store.trackInfo(id: id)
        XCTAssertNotEqual(old?.title, fields.title)
        try db.executeScript("DROP TRIGGER reject_edit")
        try await service.saveMetadata(id: id, fields: fields)
        let refreshed = try await store.trackInfo(id: id)
        XCTAssertEqual(refreshed?.title, fields.title)
    }

    func testConcurrentSaveIsRejectedAndWriterFailureRestoresPlayback() async throws {
        let writer = HeldMetadataWriter()
        let (service, _, playback, _, id) = try await setup(writer: writer)
        let fields = MetadataUpdate(try await service.metadataForEditing(id: id))
        try await playback.playTracks([id], start: id)
        let save = Task { try await service.saveMetadata(id: id, fields: fields) }
        for _ in 0..<1000 {
            if await writer.entered { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        do { try await service.saveMetadata(id: id, fields: fields); XCTFail("Concurrent save") }
        catch { XCTAssertEqual(error as? LibraryError, .busy) }
        await writer.release(reject: true)
        do { try await save.value; XCTFail("Writer failure") } catch is MetadataSaveFailure {}
        let restored = await playback.snapshot()
        XCTAssertEqual(restored.state, .playing)
        XCTAssertEqual(restored.current?.id, id)
    }
    func testPlaybackRestoresStatesAndClampsPositionToUpdatedDuration() async throws {
        for state in [PlaybackState.playing, .paused, .stopped] {
            let audio = MetadataAudio()
            let (_, store, playback, _, id) = try await setup(audio: audio)
            let existing = try await store.tracks(root: nil)
            var value = try LibraryPolicy.build(XCTUnwrap(existing.first), settings: LibrarySettings(), identity: MD5LibraryIdentity().id)
            value.track.duration = 100
            try await store.persist(value)
            try await playback.playTracks([id], start: id)
            if state == .paused { try await playback.pause() }
            if state == .stopped { try await playback.stop() }
            await audio.setPosition(37)
            let token = try await playback.prepareMetadataEdit(trackID: id)
            let closed = await audio.loaded
            XCTAssertNil(closed)
            value.track.duration = 10
            value.track.title = "Fresh title"
            try await store.persistMetadataEdit(value)
            try await playback.finishMetadataEdit(trackID: id, session: token)
            let result = await playback.snapshot()
            XCTAssertEqual(result.state, state)
            XCTAssertEqual(result.current?.title, "Fresh title")
            XCTAssertEqual(result.position, state == .stopped ? 0 : 10)
        }
    }

    func testNewPlaybackSelectionWinsAndEditedPreloadStaysClosed() async throws {
        let audio = MetadataAudio()
        let (_, store, playback, directory, id) = try await setup(audio: audio)
        let other = Track(id: "other", path: directory.appendingPathComponent("other.flac").path, title: "Other", duration: 100)
        try await store.persist(TrackImport(track: other, album: Album(), artists: [], albumArtists: [], genres: [], composers: [], lyrics: ""))
        try await playback.playTracks([id, other.id], start: id)
        let token = try await playback.prepareMetadataEdit(trackID: id)
        try await playback.select(other.id)
        try await playback.finishMetadataEdit(trackID: id, session: token)
        let newer = await playback.snapshot()
        XCTAssertEqual(newer.current?.id, other.id)
        XCTAssertEqual(newer.state, .playing)
        try await playback.playTracks([other.id, id], start: other.id)
        let initialPreload = await audio.enqueued
        XCTAssertNotNil(initialPreload)
        let preloadToken = try await playback.prepareMetadataEdit(trackID: id)
        let closed = await audio.enqueued
        XCTAssertNil(closed)
        do { try await playback.select(id); XCTFail("Edited track must not open") }
        catch { XCTAssertEqual(error as? LibraryError, .busy) }
        try await playback.select(other.id)
        let stillClosed = await audio.enqueued
        XCTAssertNil(stillClosed)
        try await playback.finishMetadataEdit(trackID: id, session: preloadToken)
        let freshPreload = await audio.enqueued
        XCTAssertNotNil(freshPreload)
    }

    func testNativeDecoderReopensFileAfterMetadataReplacement() async throws {
        let directory = try directory()
        let url = directory.appendingPathComponent("native.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 192_000))
            buffer.frameLength = 192_000
            try file.write(from: buffer)
        }
        let files = NativeLibraryFiles()
        let folder = try await files.select(directory)
        let audio = SFBAudioOutput(artworkDirectory: directory)
        try await audio.prepare()
        addTeardownBlock { await audio.close() }
        await audio.volume(0, muted: true)
        try await audio.load(path: url.path, folder: folder)
        try await audio.play()
        try await Task.sleep(for: .milliseconds(150))
        await audio.stop()
        let writer = TagLibMetadataWriter()
        var fields = MetadataUpdate(try await writer.read(path: url.path))
        fields.title = "Native decoder edit"
        fields.releaseDate = "2024-06"
        fields.originalDate = "1998"
        try await writer.write(path: url.path, fields: fields)
        try await audio.load(path: url.path, folder: folder)
        try await audio.play()
        try await Task.sleep(for: .milliseconds(250))
        let position = await audio.position()
        XCTAssertGreaterThan(position, 0)
        let saved = try await writer.read(path: url.path)
        XCTAssertEqual(saved.track.title, fields.title)
    }

    @MainActor
    func testFormLoadsRawTagsAndRejectsInvalidInputWithoutWriting() async throws {
        let (service, _, _, directory, id) = try await setup()
        let track = Track(id: id)
        let model = MetadataEditModel(track: track, library: service)
        let file = directory.appendingPathComponent("sample.flac")
        let bytes = try Data(contentsOf: file)
        let metadata = try await service.metadataForEditing(id: id)
        await model.load()
        XCTAssertTrue(model.ready)
        XCTAssertEqual(model.draft.artist, metadata.track.rawArtistNames)
        XCTAssertEqual(model.draft.releaseDate, metadata.track.releaseDate)
        XCTAssertEqual(model.draft.originalDate, metadata.track.originalDate)
        XCTAssertEqual(model.draft.lyrics, metadata.lyrics)
        model.numbers[.bpm] = "12x"
        let invalidNumber = await model.save()
        XCTAssertFalse(invalidNumber)
        XCTAssertEqual(model.errorKey, "metadata.invalid_number")
        model.numbers[.bpm] = "0"
        model.draft.releaseDate = "2023-02-29"
        let invalidDate = await model.save()
        XCTAssertFalse(invalidDate)
        XCTAssertEqual(model.errorKey, "metadata.invalid_date")
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    @MainActor
    func testDismissingLoadErrorKeepsRetryAvailableUntilLoadSucceeds() async throws {
        let (service, _, _, directory, id) = try await setup()
        let file = directory.appendingPathComponent("sample.flac")
        let moved = directory.appendingPathComponent("held.flac")
        try FileManager.default.moveItem(at: file, to: moved)
        defer { if FileManager.default.fileExists(atPath: moved.path) { try? FileManager.default.moveItem(at: moved, to: file) } }
        let model = MetadataEditModel(track: Track(id: id), library: service)
        await model.load()
        XCTAssertTrue(model.loadFailed)
        XCTAssertFalse(model.ready)
        XCTAssertEqual(model.errorKey, "metadata.load_failed")
        model.errorKey = nil
        model.errorDetail = nil
        XCTAssertTrue(model.loadFailed)
        XCTAssertFalse(model.ready)
        try FileManager.default.moveItem(at: moved, to: file)
        await model.load()
        XCTAssertTrue(model.ready)
        XCTAssertFalse(model.loadFailed)
        XCTAssertNil(model.errorKey)
    }

}
