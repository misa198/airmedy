import Foundation

/// `PlaybackAudio` over the app-owned `AudioEngineGraph` (SFBAudioEngine decoders,
/// one AVAudioEngine) plus macOS media controls. Owns the security scopes of the
/// active, queued and outgoing files.
actor SFBAudioOutput: PlaybackAudio {
    private struct ScopedFile { let root: URL; let file: URL }
    private var graph: AudioEngineGraph?
    private var activeFile: ScopedFile?
    private var queuedFile: ScopedFile?
    private var outgoingFile: ScopedFile?
    private var subscribers: [UUID: AsyncStream<PlaybackEvent>.Continuation] = [:]
    private let artworkDirectory: URL
    private let log: AppLog
    private let controls = MacMediaControls()
    private var mediaRevision: UInt64 = 0
    private var mediaTrackID: String?
    private var crossfadeSeconds = 0.0
    nonisolated let spectrum = SFBOutputSpectrum()

    init(artworkDirectory: URL, log: AppLog = AppLog("audio")) {
        self.artworkDirectory = artworkDirectory
        self.log = log
    }

    func prepare() async throws {
        guard graph == nil else { return }
        let made: AudioEngineGraph
        do {
            made = try await AudioEngineGraph.make(log: log) { [weak self] event in
                Task { await self?.handle(event) }
            }
        } catch {
            throw PlaybackError.audioUnavailable
        }
        // Another prepare may have finished while this one awaited.
        guard graph == nil else {
            made.close()
            return
        }
        graph = made
        spectrum.attach(made)
    }

    func supportsStereoWidth() -> Bool { graph?.supportsStereoWidth ?? false }

    func events() async -> AsyncStream<PlaybackEvent> {
        await controls.setup { [weak self] command in
            Task { await self?.remote(command) }
        }
        let id = UUID()
        return AsyncStream { continuation in
            subscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }

    private func removeSubscriber(_ id: UUID) { subscribers.removeValue(forKey: id) }

    private func handle(_ event: AudioEngineEvent) {
        switch event {
        case .ended: ended()
        case .failure(let message): emit(.failure(message))
        }
    }

    private func remote(_ command: MediaCommand) {
        switch command {
        case .play: emit(.play)
        case .pause: emit(.pause)
        case .togglePlayPause: emit(graph?.playing == true ? .pause : .play)
        case .next: emit(.next)
        case .previous: emit(.previous)
        case .seek(let seconds): emit(.seek(seconds))
        }
    }

    func load(path: String, folder: AccessibleFolder) throws {
        guard let graph else { throw PlaybackError.audioUnavailable }
        let scoped = try scopedFile(path: path, folder: folder)
        guard graph.load(path: scoped.file.path) else {
            scoped.root.stopAccessingSecurityScopedResource()
            releaseScopes()
            throw PlaybackError.audioUnavailable
        }
        releaseScopes()
        activeFile = scoped
    }

    func enqueue(path: String, folder: AccessibleFolder) throws {
        guard let graph else { throw PlaybackError.audioUnavailable }
        clearEnqueued()
        let scoped = try scopedFile(path: path, folder: folder)
        guard graph.enqueueNext(path: scoped.file.path) else {
            scoped.root.stopAccessingSecurityScopedResource()
            throw PlaybackError.audioUnavailable
        }
        queuedFile = scoped
    }

    func clearEnqueued() {
        graph?.clearEnqueued()
        if let queuedFile { queuedFile.root.stopAccessingSecurityScopedResource() }
        queuedFile = nil
    }
    func setCrossfade(_ seconds: Double) {
        crossfadeSeconds = seconds
        graph?.setCrossfade(seconds)
    }
    func startPreloaded(nextGainDB: Double) throws {
        guard let graph, let queuedFile else { throw PlaybackError.audioUnavailable }
        // The idle deck becomes active only once it starts.
        graph.setPreloadedGain(nextGainDB)
        guard graph.startPreloaded() else { throw PlaybackError.audioUnavailable }
        activeFile?.root.stopAccessingSecurityScopedResource()
        activeFile = queuedFile
        self.queuedFile = nil
    }
    func beginCrossfade(duration: Double, nextGainDB: Double) throws {
        guard let graph, let queuedFile, graph.beginCrossfade(duration: duration, nextGainDB: nextGainDB) else {
            throw PlaybackError.audioUnavailable
        }
        outgoingFile = activeFile
        activeFile = queuedFile
        self.queuedFile = nil
    }
    func finishCrossfade() {
        graph?.finishCrossfade()
        if let outgoingFile { outgoingFile.root.stopAccessingSecurityScopedResource() }
        outgoingFile = nil
    }
    func applyEQ(profile: EQProfile, enabled: Bool, preamp: Double, width: Double) {
        guard let graph else { return }
        for (index, gain) in profile.gains.enumerated() {
            graph.setEQBand(index: index, frequency: EQPreset.frequencies[index], gain: gain, bandwidth: 1)
        }
        graph.setEQEnabled(enabled)
        graph.setEQPreamp(enabled ? preamp : 0)
        graph.setStereoWidth(percent: enabled ? width : 100)
    }
    func preampGain(_ db: Double) {
        graph?.setNormalizationGain(db)
    }

    func play() async throws {
        guard let graph, graph.play() else { throw PlaybackError.audioUnavailable }
        await controls.updatePosition(graph.position(), playing: true)
    }
    func pause() async throws {
        guard let graph else { throw PlaybackError.audioUnavailable }
        graph.pause()
        await controls.updatePosition(graph.position(), playing: false)
    }
    func stop() {
        graph?.stop()
        finishCrossfade()
        releaseScopes()
    }
    func seek(_ seconds: Double) throws {
        guard let graph else { throw PlaybackError.audioUnavailable }
        graph.seek(seconds)
    }
    func volume(_ value: Double, muted: Bool) {
        graph?.setVolume(muted ? 0 : Float(value))
    }
    func position() -> Double {
        let value = graph?.position() ?? 0
        return value.isFinite && value >= 0 ? value : 0
    }
    func nowPlaying(track: Track?, state: PlaybackState, position: Double, revision: UInt64) async {
        guard revision > mediaRevision, graph != nil else { return }
        mediaRevision = revision
        guard state != .stopped, let track else {
            await controls.clear()
            mediaTrackID = nil
            return
        }
        let playing = graph?.playing ?? false
        if mediaTrackID == track.id {
            await controls.updatePosition(position, playing: playing)
            return
        }
        mediaTrackID = track.id
        let title = track.title.isEmpty ? URL(fileURLWithPath: track.path).lastPathComponent : track.title
        let artwork = artworkDirectory.appendingPathComponent(track.artworkKey)
        let artworkPath = !track.artworkKey.isEmpty && FileManager.default.fileExists(atPath: artwork.path) ? artwork.path : nil
        await controls.update(title: title, artist: track.rawArtistNames, album: track.albumTitle,
                              duration: Double(track.duration), position: position,
                              artworkPath: artworkPath, playing: playing)
    }
    func close() async {
        stop()
        spectrum.detach()
        await controls.teardown()
        if let graph {
            await controls.clear()
            graph.close()
            self.graph = nil
        }
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    private func ended() {
        if crossfadeSeconds <= 0 {
            if let activeFile { activeFile.root.stopAccessingSecurityScopedResource() }
            activeFile = queuedFile
            queuedFile = nil
        }
        emit(.ended)
    }

    private func emit(_ event: PlaybackEvent) {
        for continuation in subscribers.values { continuation.yield(event) }
    }

    private func scopedFile(path: String, folder: AccessibleFolder) throws -> ScopedFile {
        var stale = false
        let root = try URL(resolvingBookmarkData: folder.bookmark, options: [.withSecurityScope, .withoutUI],
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale, root.standardizedFileURL.resolvingSymlinksInPath().path == folder.path,
              LibraryPolicy.contains(root: folder.path, path: path), root.startAccessingSecurityScopedResource() else {
            throw LibraryError.unavailableFolder
        }
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard LibraryPolicy.contains(root: folder.path, path: file.path),
              FileManager.default.fileExists(atPath: file.path) else {
            root.stopAccessingSecurityScopedResource()
            throw PlaybackError.missingTrack
        }
        return ScopedFile(root: root, file: file)
    }

    private func releaseScopes() {
        if let activeFile { activeFile.root.stopAccessingSecurityScopedResource() }
        if let queuedFile { queuedFile.root.stopAccessingSecurityScopedResource() }
        if let outgoingFile { outgoingFile.root.stopAccessingSecurityScopedResource() }
        activeFile = nil
        queuedFile = nil
        outgoingFile = nil
    }
}
