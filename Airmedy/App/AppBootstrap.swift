import Foundation
import Observation
#if DEBUG
import AVFoundation
#endif

@MainActor
@Observable
final class AppBootstrap {
    enum Status {
        case loading
        case ready
        case failed(String)
    }

    private(set) var status: Status = .loading
    let library: LibraryService
    let analysis: AnalysisService
    let analytics: AnalyticsService
    let playback: PlaybackService
    let lastFm: LastFmService
    let musicBrainz: MusicBrainzService
    let playlists: PlaylistService
    let search: SearchService
    let artistArtworkPlugins: ArtistArtworkPluginService
    let lyricsPlugins: LyricsPluginService
    let lyrics: LyricsService
    let pairing: PairingService
    let mobileSync: MobileLibrarySyncService
    let spectrum: any PlaybackSpectrum
    let dataDirectory: URL
    private let listening: ListeningRecorder
    private let store: SQLiteStore
    private let fileLog: RotatingLogFile
    let lastFmLog: AppLog
    private var startup: Task<Void, Never>?
    private var lastFmStartup: Task<Void, Never>?
    private let url: URL?

    init(store: SQLiteStore, url: URL? = nil, notificationLocale: @escaping @MainActor @Sendable () -> Locale = { .current }) {
        self.store = store
        self.url = url
        let database = url ?? SQLiteStore.databaseURL(applicationSupport: .applicationSupportDirectory)
        let dataDirectory = database.deletingLastPathComponent()
        self.dataDirectory = dataDirectory
        let fileLog = RotatingLogFile(dataDirectory: dataDirectory)
        self.fileLog = fileLog
        let files = NativeLibraryFiles()
        let artworkDirectory = dataDirectory.appendingPathComponent("artwork", isDirectory: true)
        let audio = SFBAudioOutput(artworkDirectory: artworkDirectory, log: AppLog("audio", file: fileLog))
        let artworkCache = DiskArtworkCache(directory: artworkDirectory)
        let palette = ArtworkPaletteReader(directory: artworkDirectory)
        let notifier = MacTrackNotifier(artwork: artworkCache, locale: notificationLocale,
                                        log: AppLog("notifications", file: fileLog))
        spectrum = audio.spectrum
        #if DEBUG
        let lastFmServiceSuffix = ".lastfm.cli.dev"
        #else
        let lastFmServiceSuffix = ".lastfm.cli"
        #endif
        // Test hosts use a separate Keychain item so they never read or replace the user's session.
        let keychainService = (Bundle.main.bundleIdentifier ?? "misa198.Airmedy") + (url == nil ? lastFmServiceSuffix : ".lastfm.cli.test")
        let lastFmLog = AppLog("lastfm", file: fileLog)
        self.lastFmLog = lastFmLog
        let listeningLog = AppLog("listening", file: fileLog)
        analytics = AnalyticsService(repository: store)
        lastFm = LastFmService(api: LastFmHTTPClient(credentials: .bundled(), log: lastFmLog),
                               store: KeychainLastFmSessionStore(service: keychainService), catalog: store,
                               report: { lastFmLog.error($0) }, trace: lastFmLog.debugSink)
        let musicBrainzLog = AppLog("musicbrainz", file: fileLog)
        let musicBrainz = MusicBrainzService(cache: store, transport: MusicBrainzHTTPClient(trace: musicBrainzLog.debugSink),
                                             report: musicBrainzLog.warning)
        self.musicBrainz = musicBrainz
        listening = ListeningRecorder(repository: store, sink: lastFm,
                                      report: { listeningLog.error($0) }, trace: listeningLog.debugSink)
        let artworkLog = AppLog("artist-artwork", file: fileLog)
        let artworkTrace = artworkLog.debugSink
        let pluginHTTP = ArtistArtworkPluginHTTP(transport: URLSessionLyricsPluginHTTP(), trace: artworkTrace)
        let artistArtworkPlugins = ArtistArtworkPluginService(store: FileArtistArtworkPluginStore(
            root: FileArtistArtworkPluginStore.defaultRoot(dataDirectory: dataDirectory), http: pluginHTTP),
            settings: store, musicBrainz: musicBrainz, trace: artworkTrace)
        self.artistArtworkPlugins = artistArtworkPlugins
        var artworkDownload: ArtistArtworkDownload = { url, hosts in
            try await ArtistArtworkHTTP.download(url, allowedHosts: hosts, trace: artworkTrace)
        }
        let queryArtworkProviders: Bool
        #if DEBUG
        if url != nil, let directory = Self.artistArtworkFixtureDirectory {
            artworkDownload = { url, _ in try await Self.downloadArtistArtworkFixture(url, in: directory) }
            queryArtworkProviders = true
        } else {
            queryArtworkProviders = url == nil
        }
        #else
        queryArtworkProviders = true
        #endif
        let artistArtwork = ArtistArtworkLookup(repository: store, cache: artworkCache, plugins: artistArtworkPlugins,
                                               download: artworkDownload, report: artworkLog.warning,
                                               queryProviders: queryArtworkProviders, trace: artworkTrace)
        let lyricsLog = AppLog("lyrics", file: fileLog)
        let pluginStore = FileLyricsPluginStore(
            bundled: FileLyricsPluginStore.bundledDirectory,
            root: FileLyricsPluginStore.defaultRoot(dataDirectory: dataDirectory), trace: lyricsLog.debugSink)
        let lyricsPlugins = LyricsPluginService(store: pluginStore, settings: store)
        self.lyricsPlugins = lyricsPlugins
        let providers = LyricsProviderLookup(store: pluginStore, preferences: lyricsPlugins.preferences,
                                            report: lyricsLog.error, trace: lyricsLog.debugSink)
        lyrics = LyricsService(repository: store, localFiles: FileLocalLyricsStore(files: files), files: files,
                               providers: providers, parser: NativeLyricsContentParser(), report: lyricsLog.error)
        playback = PlaybackService(repository: store, audio: audio,
                                   power: MacSleepInhibitor(), notifier: notifier,
                                   palette: palette, listening: listening, lyrics: lyrics)
        let lastFm = lastFm
        let playback = playback
        analysis = AnalysisService(repository: store, analyzer: FFmpegAudioAnalyzer(), files: files,
                                   onEnabledChanged: { await playback.analysisChanged($0) })
        let analysis = analysis
        library = LibraryService(repository: store, files: files, extractor: TagLibMetadataExtractor(),
                                 artwork: artworkCache,
                                 identity: MD5LibraryIdentity(), metadataWriter: TagLibMetadataWriter(), metadataPlayback: playback,
                                 metadataArtworkFiles: NativeMetadataArtworkFiles(),
                                 artistArtwork: artistArtwork,
                                 workers: min(ProcessInfo.processInfo.activeProcessorCount, 8),
                                 onChanged: { try await analysis.libraryChanged() },
                                 onTracksDeleted: { try await playback.removeDeletedTracks($0) },
                                 onFavoriteChanged: { change in
                                     await playback.syncFavorite(change)
                                     lastFm.favoriteChanged(change)
                                 })
        let playlistLog = AppLog("playlists", file: fileLog)
        playlists = PlaylistService(repository: store, artwork: artworkCache, palette: palette,
                                    files: NativePlaylistFiles(), trace: playlistLog.debugSink)
        let playlists = playlists
        search = SearchService(repository: store, playlistPreview: {
            try await playlists.previewTracks(id: $0, limit: SearchService.playlistPreviewLimit)
        })
        let library = library
        let syncLog = AppLog("mobile-sync", file: fileLog)
        let crypto = CryptoKitSyncCrypto()
        let info = Bundle.main.infoDictionary
        let broker = MQTTSyncBroker(local: MobileSyncPeerVersion(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "",
            build: (info?["CFBundleVersion"] as? String).flatMap { Int($0) } ?? 0,
            syncProtocols: MobileSyncProtocol.supportedVersions,
            minimumPeerBuild: MobileSyncProtocol.minimumMobileBuild))
        let pairingKeys: any PairingKeyStore = if url == nil {
            KeychainPairingKeyStore(
                item: SystemKeychainItem(service: dataDirectory.lastPathComponent + ".mobile-pairing",
                                         account: "desktop-ed25519", label: "Airmedy mobile pairing key"),
                dataDirectory: dataDirectory)
        } else {
            FilePairingKeyStore(dataDirectory: dataDirectory)
        }
        let mobileSync = MobileLibrarySyncService(
            repository: store, pairing: store, keys: pairingKeys, crypto: crypto, broker: broker, server: NWSyncHTTPServer(),
            files: NativeMobileSyncFiles(files: files, artwork: artworkCache, artworkDirectory: artworkDirectory),
            lyrics: lyrics,
            onPlaylistsChanged: { await playlists.externallyChanged(playlistIDs: $0) },
            onFavoritesChanged: { await library.favoritesChangedExternally($0) },
            report: { syncLog.error($0, detail: $1) })
        self.mobileSync = mobileSync
        pairing = PairingService(repository: store, keys: pairingKeys, crypto: crypto, broker: broker,
                                 advertiser: DNSServicePairingAdvertiser(), network: SystemNetworkAddresses(),
                                 networkEvents: SystemLocalNetworkEvents(),
                                 hostName: { Host.current().localizedName },
                                 onDeviceOffline: { await mobileSync.cancelIfActive(deviceID: $0) },
                                 report: { syncLog.error($0, detail: $1) })
    }

    func start() {
        guard startup == nil else { return }
        if case .ready = status { return }
        status = .loading
        // Keychain restore is independent of storage and must not delay or fail library startup.
        if lastFmStartup == nil {
            lastFmStartup = Task { [lastFm] in await lastFm.start() }
        }
        startup = Task { [store, url, fileLog, library, analysis, playback, listening, pairing, mobileSync] in
            let log = AppLog("startup", file: fileLog)
            do {
                // Migrate the old native data directory before creating its replacement.
                let database = try await store.prepareDatabaseURL(url)
                fileLog.start()
                log.info("Starting Airmedy")
                try await store.open(url: database)
                #if DEBUG
                let environment = ProcessInfo.processInfo.environment
                if let url, environment["AIRMEDY_UI_TEST_PREFERENCES"] != nil,
                   let fixture = environment["AIRMEDY_UI_TEST_LYRICS_FIXTURE"], ["1", "auxiliary"].contains(fixture) {
                    try await seedLyricsFixture(in: url.deletingLastPathComponent(), withAuxiliaryTracks: fixture == "auxiliary")
                }
                if let url, environment["AIRMEDY_UI_TEST_PREFERENCES"] != nil,
                   environment["AIRMEDY_UI_TEST_ANALYTICS_FIXTURE"] == "1" {
                    try await seedAnalyticsFixture(in: url.deletingLastPathComponent())
                }
                if let url, environment["AIRMEDY_UI_TEST_PREFERENCES"] != nil,
                   let fixture = environment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"], ["1", "entity-scroll"].contains(fixture) {
                    // Solid blue PNG gives the fixture album a distinct cover.
                    let cover = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAADAAAAAwCAIAAADYYG7QAAAAQklEQVR4nO3OQQ0AIAwAsanBJEpxgwuOR5MK6Kx9vjL5QEhISKgeCAkJCdUDISEhoXogJCQkVA+EhISE6oGQkNBjF1YmSsTGVwvxAAAAAElFTkSuQmCC")!
                    let cache = DiskArtworkCache(directory: url.deletingLastPathComponent().appendingPathComponent("artwork"))
                    let album = Album(id: "track-info-fixture-album", title: "Fixture Album",
                                      normalizationKey: "fixture album", artworkKey: try await cache.save(cover))
                    let track = Track(id: "track-info-fixture", path: "/fixture.flac",
                                      title: "Drawer Fixture", sortTitle: "Drawer Fixture", albumID: album.id,
                                      sampleRate: 96_000, bitDepth: 24, format: "flac", copyright: "Drawer Copyright")
                    let artist = Artist(id: "track-info-fixture-artist", name: "Fixture Artist",
                                        normalizationKey: "fixture artist", sortName: "Fixture Artist")
                    let genre = Genre(id: "track-info-fixture-genre", name: "Fixture Genre", normalizationKey: "fixture genre")
                    let composer = Composer(id: "track-info-fixture-composer", name: "Fixture Composer",
                                            normalizationKey: "fixture composer")
                    try await store.persist(TrackImport(track: track, album: album, artists: [artist], albumArtists: [],
                                                        genres: [genre], composers: [composer], lyrics: ""))
                    if fixture == "entity-scroll" {
                        let names = (10..<50).map { "Early Artist \($0)" }
                            + (10..<30).map { "Later Artist \($0)" }
                        let artists = names.map {
                            Artist(id: $0, name: $0, normalizationKey: $0.lowercased(), sortName: $0)
                        }
                        let track = Track(id: "entity-scroll-fixture", path: "/entity-scroll.flac",
                                          title: "Entity Scroll Fixture", sortTitle: "Entity Scroll Fixture")
                        try await store.persist(TrackImport(track: track, album: Album(), artists: artists,
                                                            albumArtists: [], genres: [], composers: [], lyrics: ""))
                    }
                }
                if url != nil, environment["AIRMEDY_UI_TEST_PREFERENCES"] != nil,
                   environment["AIRMEDY_UI_TEST_LIBRARY_SCROLL_FIXTURE"] == "1" {
                    for index in 10...59 {
                        let album = Album(id: "scroll-album-\(index)", title: "Scroll Album \(index)",
                                          normalizationKey: "scroll album \(index)")
                        let title = "Scroll Track \(index)"
                        let track = Track(id: "scroll-track-\(index)", path: "/scroll-fixture/\(index).flac",
                                          title: title, sortTitle: title, albumID: album.id)
                        try await store.persist(TrackImport(track: track, album: album, artists: [], albumArtists: [],
                                                            genres: [], composers: [], lyrics: ""))
                    }
                }
                if let url, Self.artistArtworkFixtureDirectory != nil {
                    try await seedArtistArtworkFixture(in: url.deletingLastPathComponent())
                }
                if url != nil, environment["AIRMEDY_UI_TEST_PREFERENCES"] != nil,
                   environment["AIRMEDY_UI_TEST_QUEUE_FIXTURE"] == "1" {
                    let ids = (1...48).map { "Queue Track \($0)" }
                    for id in ids {
                        let track = Track(id: id, path: "/fixture/\(id).flac", title: id, sortTitle: id, duration: 223)
                        try await store.persist(TrackImport(track: track, album: Album(), artists: [], albumArtists: [],
                                                            genres: [], composers: [], lyrics: ""))
                    }
                    try await store.savePlayback(SavedPlayback(original: ids, order: ids, currentID: ids[31]))
                }
                #endif
                await listening.start()
                try await analysis.start()
                try await playback.start()
                try await library.start()
                do { try await mobileSync.start() } catch {
                    log.error("Mobile sync startup failed", detail: error.localizedDescription)
                }
                // Hosted tests never open a LAN broker.
                if url == nil { await pairing.start() }
                status = .ready
            } catch {
                if !(error is CancellationError) {
                    let failure = error as NSError
                    log.error("Airmedy startup failed (\(failure.domain) \(failure.code))", detail: failure.localizedDescription)
                }
                status = .failed(error.localizedDescription)
            }
            startup = nil
        }
    }

    func shutdown() async throws {
        startup?.cancel()
        await startup?.value
        await lastFm.shutdown()
        await lastFmStartup?.value
        await pairing.shutdown()
        await mobileSync.shutdown()
        await library.shutdown()
        try await playback.shutdown()
        // Drain listening writes, including the final span, before storage closes.
        await listening.shutdown()
        await playlists.shutdown()
        await analysis.shutdown()
        await musicBrainz.shutdown()
        await store.close()
        await fileLog.finish()
    }

    isolated deinit {
        startup?.cancel()
        lastFmStartup?.cancel()
    }
}

#if DEBUG
private extension AppBootstrap {
    static var artistArtworkFixtureDirectory: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["AIRMEDY_UI_TEST_PREFERENCES"] != nil,
              let path = environment["AIRMEDY_UI_TEST_ARTIST_ARTWORK_FIXTURE"], path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func seedArtistArtworkFixture(in directory: URL) async throws {
        let plugin = FileArtistArtworkPluginStore.defaultRoot(dataDirectory: directory).appendingPathComponent("fixture")
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        let manifest = """
        {"api_version":1,"type":"artist_artwork_provider","id":"fixture","name":"Fixture",
         "entry":"main.lua","allowed_hosts":["example.com"]}
        """
        let script = """
        return {search = function(query)
            local url = "https://example.com/" .. host.urlencode(query.artist_name)
            return {{artist_name=query.artist_name, external_id=query.artist_name, image_url=url, source_url=url}}
        end}
        """
        try Data(manifest.utf8).write(to: plugin.appendingPathComponent("plugin.json"))
        try Data(script.utf8).write(to: plugin.appendingPathComponent("main.lua"))
        try await store.saveArtistArtworkProviderPreferences([.init(id: "fixture"), .init(id: "wikimedia", enabled: false)])
        let automatic = ProcessInfo.processInfo.environment["AIRMEDY_UI_TEST_ARTIST_ARTWORK_MANUAL"] != "1"
        try await store.saveArtistArtworkAutomaticFetchEnabled(automatic)

        for number in 1...24 {
            let name = String(format: "Other Artist %02d", number)
            let id = "other-artist-\(number)"
            let artist = Artist(id: id, name: name, normalizationKey: LibraryPolicy.normalizationKey(name), sortName: name)
            let track = Track(id: id, path: "/fixture/\(id).flac", title: "Other Track \(number)")
            try await store.persist(TrackImport(track: track, album: Album(), artists: [artist], albumArtists: [],
                                                genres: [], composers: [], lyrics: ""))
        }
    }

    nonisolated static func downloadArtistArtworkFixture(_ url: URL, in directory: URL) async throws -> Data {
        let name = url.lastPathComponent.replacingOccurrences(of: "+", with: " ")
        try Data().write(to: directory.appendingPathComponent("requested-\(name)"))
        guard name == "Fixture Artist" else { return Data() }
        let release = directory.appendingPathComponent("release-artist-artwork")
        let deadline = ContinuousClock.now + .seconds(25)
        while !FileManager.default.fileExists(atPath: release.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        return try Data(contentsOf: release)
    }

    func seedAnalyticsFixture(in directory: URL) async throws {
        let folder = directory.appendingPathComponent("Analytics Fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = folder.appendingPathComponent("1.wav")
        try writeSilentFixture(to: audio, duration: 30)
        try await store.addFolder(NativeLibraryFiles().select(folder), replacing: [])
        try await store.saveSettings(LibrarySettings(interval: "manual"))
        let now = Date()
        for index in 1...7 {
            let file = folder.appendingPathComponent("\(index).wav")
            if file != audio { try FileManager.default.linkItem(at: audio, to: file) }
            let path = file.resolvingSymlinksInPath().path
            let title = "Analytics Track \(index)"
            let track = Track(id: MD5LibraryIdentity().id(path), path: path, title: title, sortTitle: title,
                              duration: 30, sampleRate: 48_000, bitDepth: 16, format: "wav")
            try await store.persist(TrackImport(track: track, album: Album(), artists: [], albumArtists: [],
                                                genres: [], composers: [], lyrics: ""))
            let seconds = 25 - index
            try await store.recordSession(ListeningSession(id: track.id, trackID: track.id,
                startedAt: now - Double(seconds), endedAt: now, listenedSeconds: seconds, qualifiedPlay: true))
        }
    }

    func writeSilentFixture(to url: URL, duration: Int) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000),
              let channels = buffer.floatChannelData else { throw CocoaError(.fileWriteUnknown) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        buffer.frameLength = 48_000
        for channel in 0..<2 { channels[channel].initialize(repeating: 0, count: Int(buffer.frameLength)) }
        for _ in 0..<duration { try file.write(from: buffer) }
    }

    func seedLyricsFixture(in directory: URL, withAuxiliaryTracks: Bool) async throws {
        let folder = directory.appendingPathComponent("Lyrics Fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Lyrics Fixture.wav")
        let duration = 30
        try writeSilentFixture(to: url, duration: duration)
        let access = try await NativeLibraryFiles().select(folder)
        try await store.addFolder(access, replacing: [])
        // The seeded track must remain stable while the UI test plays it.
        try await store.saveSettings(LibrarySettings(interval: "manual"))
        let path = url.resolvingSymlinksInPath().path
        let track = Track(id: MD5LibraryIdentity().id(path), path: path,
                          title: "Lyrics Fixture", sortTitle: "Lyrics Fixture", duration: duration)
        try await store.persist(TrackImport(track: track, album: Album(), artists: [], albumArtists: [],
                                            genres: [], composers: [], lyrics: ""))
        if withAuxiliaryTracks {
            let ttml = """
            <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
                xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word" xml:lang="ja">
              <head><metadata>
                <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
                  <translations>
                    <translation xml:lang="en"><text for="L1">English phrase</text></translation>
                    <translation xml:lang="vi"><text for="L1">Vietnamese phrase</text></translation>
                  </translations>
                  <transliterations>
                    <transliteration xml:lang="ja-Latn"><text for="L1"><span begin="0.000" end="6.000">Latin</span> <span begin="6.000" end="12.000">phrase</span></text></transliteration>
                    <transliteration xml:lang="ja-Kana"><text for="L1">Katakana phrase</text></transliteration>
                  </transliterations>
                </iTunesMetadata>
              </metadata></head>
              <body><div>
                <p begin="0.000" end="12.000" itunes:key="L1"><span begin="0.000" end="6.000">First</span> <span begin="6.000" end="12.000">phrase</span></p>
                <p begin="12.000" end="30.000" itunes:key="L2">Second phrase</p>
              </div></body>
            </tt>
            """
            try await store.saveLyrics(Lyric(content: ttml, source: "fixture", format: .ttml), trackID: track.id)
        } else {
            let lrc = """
            [00:00.00] First phrase
            [00:12.00]Second phrase
            [00:16.00]Third phrase
            [00:20.00]Last phrase
            """
            try lrc.write(
                to: url.deletingPathExtension().appendingPathExtension("lrc"), atomically: true, encoding: .utf8)
        }
        try await store.savePlayback(SavedPlayback(original: [track.id], order: [track.id], currentID: track.id))
    }
}
#endif
