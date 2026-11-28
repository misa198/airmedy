import Foundation

nonisolated struct LibraryIssue: Sendable, Equatable {
    var path: String
    var message: String
    var reason: LibraryError? = nil
}

nonisolated struct LibrarySnapshot: Sendable {
    var folders: [WatchedFolder] = []
    var settings = LibrarySettings()
    var count = 0
    var pendingResync = false
    var busy = false
    var background = false
    var current = 0
    var total = 0
    var path = ""
    var phase: Phase = .idle
    var failed = 0
    var issues: [LibraryIssue] = []
    var revision = 0
    enum Phase: String, Sendable { case idle, scanning, importing, splitting, removing, indexing, complete, cancelled, failed }
}

/// A persisted favorite flip, published only for explicit favorite changes,
/// never for imports or metadata refreshes.
nonisolated struct FavoriteChange: Sendable, Equatable {
    var trackID: String
    var isFavorite: Bool
}

nonisolated protocol LibraryClock: Sendable {
    func sleep(for duration: Duration) async throws
}

nonisolated struct SystemLibraryClock: LibraryClock {
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}

actor LibraryService {
    private let repository: any LibraryRepository
    private let files: any LibraryFiles
    private let metadataArtworkFiles: (any MetadataArtworkFiles)?
    private let metadataWriter: (any MetadataWriter)?
    private let metadataPlayback: (any MetadataPlayback)?
    private let extractor: any MetadataExtractor
    private let artwork: any ArtworkCache
    private let artistArtwork: ArtistArtworkLookup?
    private let identity: any LibraryIdentity
    private let clock: any LibraryClock
    private let onChanged: @Sendable () async throws -> Void
    private let onTracksDeleted: @Sendable (Set<String>) async throws -> Void
    private let onFavoriteChanged: @Sendable (FavoriteChange) async -> Void
    private let workers: Int
    private var snapshot = LibrarySnapshot()
    private var state: LibraryState?
    private var subscribers: [UUID: AsyncStream<LibrarySnapshot>.Continuation] = [:]
    private var favoriteSubscribers: [UUID: AsyncStream<FavoriteChange>.Continuation] = [:]
    private var job: Task<Void, Never>?
    private var mutation: (cancel: () -> Void, wait: () async throws -> Void)?
    private var mutationID: UUID?
    private var scheduler: Task<Void, Never>?
    private var stopped = false
    private static let metadataVersion = 1

    init(repository: any LibraryRepository, files: any LibraryFiles, extractor: any MetadataExtractor,
         artwork: any ArtworkCache, identity: any LibraryIdentity, clock: any LibraryClock = SystemLibraryClock(),
         metadataWriter: (any MetadataWriter)? = nil, metadataPlayback: (any MetadataPlayback)? = nil,
         metadataArtworkFiles: (any MetadataArtworkFiles)? = nil,
         artistArtwork: ArtistArtworkLookup? = nil,
         workers: Int = 8, onChanged: @escaping @Sendable () async throws -> Void = {},
         onTracksDeleted: @escaping @Sendable (Set<String>) async throws -> Void = { _ in },
         onFavoriteChanged: @escaping @Sendable (FavoriteChange) async -> Void = { _ in }) {
        self.repository = repository
        self.files = files
        self.metadataArtworkFiles = metadataArtworkFiles
        self.metadataWriter = metadataWriter
        self.metadataPlayback = metadataPlayback
        self.extractor = extractor
        self.artwork = artwork
        self.artistArtwork = artistArtwork
        self.identity = identity
        self.clock = clock
        self.onChanged = onChanged
        self.onTracksDeleted = onTracksDeleted
        self.onFavoriteChanged = onFavoriteChanged
        self.workers = max(1, min(workers, 8))
    }

    func start() async throws {
        stopped = false
        try await refresh()
        if scheduler == nil { schedule(initialDelay: true) }
    }

    func updates() -> AsyncStream<LibrarySnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<LibrarySnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        subscribers[id] = continuation
        continuation.yield(snapshot)
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers.removeValue(forKey: id) }

    /// Every window observes the same persisted changes, so a toggle from one
    /// window (or a later toggle racing an earlier one) updates all of them.
    func favoriteChanges() -> AsyncStream<FavoriteChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<FavoriteChange>.makeStream()
        favoriteSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribeFavorites(id) } }
        return stream
    }

    private func unsubscribeFavorites(_ id: UUID) { favoriteSubscribers.removeValue(forKey: id) }

    func toggleFavorite(_ id: String) async throws -> Bool {
        try await updateFavorite(id, setTo: nil)
    }

    func addFavorites(_ ids: [String]) async throws {
        for id in ids {
            try Task.checkCancellation()
            _ = try await updateFavorite(id, setTo: true)
        }
    }

    func updateFavorite(_ id: String, setTo: Bool?) async throws -> Bool {
        let favorite = try await repository.updateFavorite(id: id, setTo: setTo)
        let change = FavoriteChange(trackID: id, isFavorite: favorite)
        for value in favoriteSubscribers.values { value.yield(change) }
        await onFavoriteChanged(change)
        return favorite
    }
    /// Favorites already persisted elsewhere (mobile reconciliation) reach the same observers.
    func favoritesChangedExternally(_ changes: [FavoriteChange]) async {
        for change in changes {
            for value in favoriteSubscribers.values { value.yield(change) }
            await onFavoriteChanged(change)
        }
    }

    func currentSnapshot() -> LibrarySnapshot { snapshot }
    func homeOverview() async throws -> HomeOverview { try await repository.homeOverview() }
    func artistDetails(id: String) async throws -> LibraryEntityDetails? { try await repository.artistDetails(id: id) }
    func genreDetails(id: String) async throws -> LibraryEntityDetails? { try await repository.genreDetails(id: id) }
    func composerDetails(id: String) async throws -> LibraryEntityDetails? { try await repository.composerDetails(id: id) }
    func allArtists() async throws -> [Artist] { try await repository.allArtists() }
    func ensureArtistArtwork(id: String) async -> String? { await artistArtwork?.ensure(id: id) }
    func storedArtistArtworkKey(id: String) async -> String? { await artistArtwork?.storedKey(id: id) }
    func artistArtworkUpdates(id: String) async -> AsyncStream<Void>? { await artistArtwork?.updates(id: id) }
    func searchArtistArtwork(name: String) async throws -> ArtistArtworkSearch {
        guard let artistArtwork else { throw ArtistArtworkEditError.unavailable }
        return try await artistArtwork.searchArtwork(name: name)
    }

    func artistArtworkData(from result: ArtistArtworkSearchResult) async throws -> Data {
        guard let artistArtwork else { throw ArtistArtworkEditError.unavailable }
        return try await artistArtwork.downloadArtwork(result)
    }

    func artistArtworkData(from url: URL) async throws -> Data { try await readMetadataArtwork(url) }

    func saveArtistArtwork(id: String, data: Data) async throws {
        guard let artistArtwork else { throw ArtistArtworkEditError.unavailable }
        try await artistArtwork.saveManualArtwork(id: id, data: data)
    }

    func allAlbums() async throws -> [Album] { try await repository.allAlbums() }
    func album(id: String) async throws -> Album? { try await repository.album(id: id) }
    func trackInfo(id: String) async throws -> Track? {
        try Task.checkCancellation()
        return try await repository.trackInfo(id: id)
    }
    func originalArtwork(for key: String) async throws -> Data? { try await artwork.original(for: key) }

    func readMetadataArtwork(_ url: URL) async throws -> Data {
        guard let metadataArtworkFiles else { throw MetadataEditError.unsupportedWrite }
        return try await metadataArtworkFiles.read(url)
    }

    func exportMetadataArtwork(_ data: Data, to url: URL) async throws {
        guard let metadataArtworkFiles else { throw MetadataEditError.unsupportedWrite }
        try await metadataArtworkFiles.export(data, to: url)
    }

    func metadataForEditing(id: String) async throws -> MetadataRead {
        guard let metadataWriter else { throw MetadataEditError.unsupportedWrite }
        let (track, folder) = try await metadataLocation(id: id)
        return try await files.withAccess(folder) { try await metadataWriter.read(path: track.path) }
    }

    private func metadataLocation(id: String) async throws -> (Track, AccessibleFolder) {
        guard let track = try await repository.trackInfo(id: id) else { throw LibraryError.missingTrack }
        let state = try await repository.state()
        guard let folder = state.folders.first(where: { LibraryPolicy.contains(root: $0.path, path: track.path) }) else {
            throw LibraryError.unavailableFolder
        }
        return (track, folder)
    }

    func saveMetadata(id: String, fields: MetadataUpdate) async throws {
        try fields.validate()
        guard metadataWriter != nil else { throw MetadataEditError.unsupportedWrite }
        try begin(background: false, phase: .importing)
        defer { snapshot.busy = false; publish() }
        try await mutate { try await self.performMetadataEdit(id: id, fields: fields) }
    }

    private func performMetadataEdit(id: String, fields: MetadataUpdate) async throws {
        guard let metadataWriter else { throw MetadataEditError.unsupportedWrite }
        var session: MetadataPlaybackSession?
        var failure: MetadataSaveFailure?
        var wroteFile = false
        do {
            let (track, folder) = try await metadataLocation(id: id)
            let settings = try await repository.state().settings
            try Task.checkCancellation()
            session = try await metadataPlayback?.prepareMetadataEdit(trackID: id)
            try await files.withAccess(folder) {
                try await metadataWriter.write(path: track.path, fields: fields)
            }
            wroteFile = true
            // Once replacement commits, finish reconciliation even during shutdown cancellation.
            let reconciliation = Task {
                var metadata = try await self.files.withAccess(folder) { try await metadataWriter.read(path: track.path) }
                if let data = metadata.artwork {
                    let key = try await self.artwork.save(data)
                    metadata.track.artworkKey = key
                    metadata.album.artworkKey = key
                }
                let value = try LibraryPolicy.build(metadata, settings: settings, identity: self.identity.id)
                try await self.repository.persistMetadataEdit(value)
                try await self.onChanged()
                try await self.refresh()
            }
            try await reconciliation.value
        } catch {
            failure = MetadataSaveFailure(stage: wroteFile ? .refresh : .write, detail: String(describing: error))
        }
        if let session {
            let recovery = Task { try await self.metadataPlayback?.finishMetadataEdit(trackID: id, session: session) }
            do { try await recovery.value }
            catch {
                if failure != nil { failure?.recoveryDetail = String(describing: error) }
                else { failure = MetadataSaveFailure(stage: .playback, detail: String(describing: error)) }
            }
        }
        if let failure {
            snapshot.phase = .failed
            throw failure
        }
        snapshot.phase = .complete
    }

    func allGenres() async throws -> [Genre] { try await repository.allGenres() }
    func allComposers() async throws -> [Composer] { try await repository.allComposers() }
    func artwork(for key: String, size: ArtworkSize) async throws -> Data? { try await artwork.artwork(for: key, size: size) }
    func waitForSync() async { await job?.value }
    func cancel() { job?.cancel() }

    func shutdown() async {
        stopped = true
        scheduler?.cancel()
        job?.cancel()
        mutation?.cancel()
        await artistArtwork?.shutdown()
        do { try await mutation?.wait() }
        catch is CancellationError {} catch { report(error, path: "") }
        await scheduler?.value
        await job?.value
        scheduler = nil
        job = nil
        for value in subscribers.values { value.finish() }
        subscribers.removeAll()
        for value in favoriteSubscribers.values { value.finish() }
        favoriteSubscribers.removeAll()
    }

    private func publish() {
        snapshot.revision += 1
        for value in subscribers.values { value.yield(snapshot) }
    }

    private func refresh() async throws {
        let state = try await repository.state()
        self.state = state
        snapshot.folders = state.folders.map(\.folder)
        snapshot.settings = state.settings
        snapshot.count = state.count
        snapshot.pendingResync = state.count > 0 && state.appliedSignature != state.settings.signature
        publish()
    }

    private func begin(background: Bool, phase: LibrarySnapshot.Phase) throws {
        guard !stopped, !snapshot.busy else { throw LibraryError.busy }
        snapshot.busy = true
        snapshot.background = background
        snapshot.phase = phase
        snapshot.current = 0
        snapshot.total = 0
        snapshot.path = ""
        snapshot.failed = 0
        snapshot.issues = []
        publish()
    }

    private func report(_ error: Error, path: String) {
        report(LibraryIssue(path: path, message: error.localizedDescription, reason: error as? LibraryError))
    }

    private func report(_ issue: LibraryIssue) {
        snapshot.failed += 1
        // Keep a bounded diagnostic sample even for libraries with many broken files.
        if snapshot.issues.count < 100 { snapshot.issues.append(issue) }
        publish()
    }

    private func mutate<Value: Sendable>(cancelWithCaller: Bool = false,
                                         _ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let id = UUID()
        let task = Task { try await operation() }
        mutation = (cancel: { task.cancel() }, wait: { _ = try await task.value })
        mutationID = id
        defer { if mutationID == id { mutation = nil; mutationID = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            if cancelWithCaller { task.cancel() }
        }
    }

    func resolvePlaylistEntries(_ entries: [M3U8Playlist.Entry]) async throws -> [String] {
        try Task.checkCancellation()
        try begin(background: true, phase: .importing)
        defer { snapshot.busy = false; publish() }
        do {
            let ids = try await mutate(cancelWithCaller: true) { try await self.ensurePlaylistTracks(entries) }
            snapshot.phase = .complete
            return ids
        } catch is CancellationError {
            snapshot.phase = .cancelled
            throw CancellationError()
        } catch {
            snapshot.phase = .failed
            throw error
        }
    }

    private func ensurePlaylistTracks(_ entries: [M3U8Playlist.Entry]) async throws -> [String] {
        let current = try await repository.state()
        var ids: [String] = []
        var inserted = false
        do {
            for entry in entries {
                try Task.checkCancellation()
                guard let folder = current.folders.first(where: {
                    LibraryPolicy.contains(root: $0.path, path: entry.path)
                }) else { continue }

                do {
                    let resolved = try await files.withAccess(folder) { [self] in
                        try await resolvePlaylistEntry(entry, in: folder, settings: current.settings)
                    }
                    ids.append(resolved.id)
                    inserted = inserted || resolved.inserted
                } catch is CancellationError { throw CancellationError() }
                catch { report(error, path: entry.path) }
            }
            try Task.checkCancellation()
        } catch {
            if inserted {
                // An already committed library track remains available even if the playlist is cancelled.
                let update = Task { try await self.refreshPlaylistImports() }
                do { try await update.value } catch { report(error, path: "") }
            }
            throw error
        }
        if inserted { try await refreshPlaylistImports() }
        return ids
    }

    private func refreshPlaylistImports() async throws {
        try await refresh()
        try await onChanged()
    }

    private func resolvePlaylistEntry(_ entry: M3U8Playlist.Entry, in folder: AccessibleFolder,
                                      settings: LibrarySettings) async throws -> (id: String, inserted: Bool) {
        let file = try await files.audioFile(at: entry.path, in: folder)
        if let id = try await repository.trackID(path: file.path) { return (id, false) }
        var metadata = try await extractor.extract(file)
        if metadata.track.title.isEmpty, !entry.title.isEmpty {
            metadata.track.title = entry.title
            if metadata.track.sortTitle.isEmpty { metadata.track.sortTitle = LibraryPolicy.sort(entry.title) }
        }
        if metadata.track.rawArtistNames.isEmpty { metadata.track.rawArtistNames = entry.artist }
        if let data = metadata.artwork {
            do {
                let key = try await artwork.save(data)
                metadata.track.artworkKey = key
                metadata.album.artworkKey = key
            } catch is CancellationError { throw CancellationError() }
            catch { report(error, path: file.path) }
        }
        let value = try LibraryPolicy.build(metadata, settings: settings, identity: identity.id)
        try Task.checkCancellation()
        try await repository.persist(value)
        return (value.track.id, true)
    }

    func addFolder(_ url: URL) async throws {
        try begin(background: false, phase: .scanning)
        try await mutate { try await self.registerFolder(url) }
    }

    private func registerFolder(_ url: URL) async throws {
        do {
            let folder = try await files.select(url)
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            let current = try await repository.state()
            let children = current.folders.filter { LibraryPolicy.contains(root: folder.path, path: $0.path) }.map(\.id)
            try await repository.addFolder(folder, replacing: children)
            try await refresh()
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            job = Task { await self.run(folders: [folder], fullSync: false) }
        } catch {
            snapshot.busy = false
            snapshot.phase = .failed
            publish()
            throw error
        }
    }

    func restoreAccess(_ folder: WatchedFolder, url: URL) async throws {
        try begin(background: false, phase: .scanning)
        try await mutate { try await self.replaceAccess(folder, url: url) }
    }

    private func replaceAccess(_ folder: WatchedFolder, url: URL) async throws {
        do {
            let selected = try await files.select(url)
            try Task.checkCancellation()
            guard !stopped, selected.path == folder.path else { throw LibraryError.unavailableFolder }
            let current = try await repository.state()
            guard current.folders.contains(where: { $0.id == folder.id }) else { throw LibraryError.unavailableFolder }
            try await repository.updateBookmark(id: folder.id, bookmark: selected.bookmark)
            try await refresh()
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            let restored = AccessibleFolder(id: folder.id, path: folder.path, bookmark: selected.bookmark)
            job = Task { await self.run(folders: [restored], fullSync: false) }
        } catch {
            snapshot.busy = false
            snapshot.phase = .failed
            publish()
            throw error
        }
    }

    func removeFolder(_ folder: WatchedFolder) async throws {
        try begin(background: false, phase: .removing)
        try await mutate { try await self.deleteFolder(folder) }
    }

    private func deleteFolder(_ folder: WatchedFolder) async throws {
        do {
            try await notifyTracksDeleted(repository.removeFolder(folder))
            try await onChanged()
            try await artwork.cleanup { [repository] in try await repository.artworkKeys() }
            try await refresh()
            snapshot.phase = .complete
            snapshot.busy = false
            publish()
        } catch {
            snapshot.busy = false
            snapshot.phase = .failed
            // A cache-cleanup failure must still refresh the committed folder deletion.
            do { try await refresh() } catch { report(error, path: "") }
            publish()
            throw error
        }
    }

    func saveSettings(_ settings: LibrarySettings) async throws {
        guard !snapshot.busy, !stopped else { throw LibraryError.busy }
        try settings.validate()
        let oldInterval = snapshot.settings.interval
        // Reserve the mutation across the repository await (including other windows).
        snapshot.busy = true
        snapshot.background = false
        snapshot.phase = .idle
        publish()
        defer { snapshot.busy = false; publish() }
        try await mutate {
            try await self.persistSettings(settings, oldInterval: oldInterval)
        }
    }

    private func persistSettings(_ settings: LibrarySettings, oldInterval: String) async throws {
        try await repository.saveSettings(settings)
        try await refresh()
        if oldInterval != settings.interval && !stopped { schedule(initialDelay: false) }
    }

    func sync(background: Bool = false) async {
        guard !stopped, !snapshot.busy else { return }
        do {
            try begin(background: background, phase: .scanning)
            try await refresh()
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            job = Task { await self.run(folders: self.state?.folders ?? [], fullSync: true) }
        } catch {
            report(error, path: "")
            snapshot.busy = false
            snapshot.phase = .failed
            publish()
        }
    }

    /// Desktop `ReindexAll` ("Optimize Search"): rebuilds the search index from the library.
    /// Overlapping requests are skipped, like sync.
    func optimizeSearch(background: Bool = false) async {
        guard !stopped, !snapshot.busy else { return }
        do {
            try begin(background: background, phase: .indexing)
            job = Task { await self.reindex() }
        } catch {
            report(error, path: "")
            snapshot.busy = false
            snapshot.phase = .failed
            publish()
        }
    }

    /// Desktop startup check: an empty index with library tracks is rebuilt in the background,
    /// which also fills the index once after the native search migration.
    func rebuildSearchIndexIfEmpty() async {
        do {
            guard try await repository.state().count > 0, try await repository.searchDocumentCount() == 0 else { return }
        } catch {
            report(error, path: "")
            return
        }
        await optimizeSearch(background: true)
    }

    private func reindex() async {
        do {
            try Task.checkCancellation()
            try await repository.rebuildSearchIndex()
            snapshot.phase = .complete
        } catch is CancellationError {
            snapshot.phase = .cancelled
        } catch {
            report(error, path: "")
            snapshot.phase = .failed
        }
        snapshot.busy = false
        job = nil
        publish()
    }

    private func run(folders: [AccessibleFolder], fullSync: Bool) async {
        let settings = snapshot.settings
        let priorCount = snapshot.count
        let force = (state?.metadataVersion ?? 0) < Self.metadataVersion
        do {
            for original in folders {
                try Task.checkCancellation()
                do {
                    var folder = original
                    if let bookmark = try await files.refreshedBookmark(folder) {
                        try await repository.updateBookmark(id: folder.id, bookmark: bookmark)
                        folder = AccessibleFolder(id: folder.id, path: folder.path, bookmark: bookmark)
                    }
                    let selected = folder
                    try await files.withAccess(selected) {
                        try await self.scanFolder(selected, settings: settings, force: force)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { report(error, path: original.path) }
            }
            try Task.checkCancellation()
            if fullSync && state?.appliedSignature != settings.signature {
                snapshot.phase = .splitting
                let tracks = try await repository.tracks(root: nil)
                snapshot.total = tracks.count
                snapshot.current = 0
                publish()
                for metadata in tracks {
                    try Task.checkCancellation()
                    try await repository.persist(LibraryPolicy.build(metadata, settings: settings, identity: identity.id))
                    snapshot.current += 1
                    snapshot.path = metadata.track.path
                    if snapshot.current % 32 == 0 { publish() }
                }
                try await repository.applySyncState(signature: settings.signature, metadataVersion: nil)
            }
            if snapshot.failed == 0 {
                try await repository.applySyncState(signature: priorCount == 0 ? settings.signature : nil,
                                                    metadataVersion: fullSync ? Self.metadataVersion : nil)
            }
            try Task.checkCancellation()
            try await artwork.cleanup { [repository] in try await repository.artworkKeys() }
            try await onChanged()
            try await refresh()
            snapshot.phase = .complete
        } catch is CancellationError {
            snapshot.phase = .cancelled
            // An owned, awaited task can read committed state even though this job is cancelled.
            let refresh = Task { try await self.refresh() }
            do { try await refresh.value } catch { report(error, path: "") }
        } catch {
            report(error, path: snapshot.path)
            snapshot.phase = .failed
        }
        snapshot.busy = false
        job = nil
        publish()
    }

    private enum Parsed: Sendable {
        case metadata(MetadataRead)
        case failure(String, String)
    }

    private func scanFolder(_ folder: AccessibleFolder, settings: LibrarySettings, force: Bool) async throws {
        snapshot.phase = .scanning
        snapshot.path = folder.path
        publish()
        let scan = try await files.scan(folder)
        try Task.checkCancellation()
        // shortcut: stamps/resplit use folder/library-sized snapshots; stream them if large-library measurements require it.
        let existing = try await repository.tracks(root: folder.path)
        let stamps = Dictionary(uniqueKeysWithValues: existing.map { ($0.track.path, $0.track) })
        let pending = scan.files.filter { file in
            guard !force, let track = stamps[file.path] else { return true }
            return track.fileSize != file.size || track.mtime != file.mtime
        }
        snapshot.total = scan.files.count
        snapshot.current = scan.files.count - pending.count
        snapshot.phase = .importing
        publish()
        let extractor = self.extractor
        try await withThrowingTaskGroup(of: Parsed.self) { group in
            var iterator = pending.makeIterator()
            func submit(_ file: ScanFile) {
                group.addTask {
                    do { return .metadata(try await extractor.extract(file)) }
                    catch is CancellationError { throw CancellationError() }
                    catch { return .failure(file.path, error.localizedDescription) }
                }
            }
            for _ in 0..<workers { if let file = iterator.next() { submit(file) } }
            while let parsed = try await group.next() {
                try Task.checkCancellation()
                switch parsed {
                case .failure(let path, let message):
                    snapshot.path = path
                    report(LibraryIssue(path: path, message: message))
                case .metadata(var metadata):
                    snapshot.path = metadata.track.path
                    if let data = metadata.artwork {
                        do {
                            let key = try await artwork.save(data)
                            metadata.track.artworkKey = key
                            metadata.album.artworkKey = key
                        } catch is CancellationError { throw CancellationError() }
                        catch { report(error, path: metadata.track.path) }
                    }
                    do {
                        try Task.checkCancellation()
                        try await repository.persist(LibraryPolicy.build(metadata, settings: settings, identity: identity.id))
                    } catch is CancellationError { throw CancellationError() }
                    catch { report(error, path: metadata.track.path) }
                }
                snapshot.current += 1
                if snapshot.current % 16 == 0 || snapshot.current == snapshot.total { publish() }
                if let file = iterator.next() { submit(file) }
            }
        }
        try Task.checkCancellation()
        for directory in scan.imageDirectories {
            do {
                if let data = try await files.artistImage(directory: directory) {
                    let key = try await artwork.save(data)
                    try await repository.setLocalArtwork(key: key, directory: directory)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { report(error, path: directory) }
        }
        try Task.checkCancellation()
        try await notifyTracksDeleted(repository.reconcile(root: folder.path, found: Set(scan.files.map(\.path))))
        try await refresh()
    }

    private func notifyTracksDeleted(_ ids: Set<String>) async throws {
        guard !ids.isEmpty else { return }
        // The deletion already committed, even if the scan was just cancelled.
        let notify = Task { try await onTracksDeleted(ids) }
        try await notify.value
    }

    private func schedule(initialDelay: Bool) {
        scheduler?.cancel()
        let clock = self.clock
        scheduler = Task { [weak self] in
            do {
                if initialDelay {
                    try await clock.sleep(for: .seconds(5))
                    await self?.rebuildSearchIndexIfEmpty()
                    await self?.waitForSync()
                }
                while !Task.isCancelled {
                    guard let self else { return }
                    let settings = await self.currentSnapshot().settings
                    if settings.interval != "manual" {
                        await self.sync(background: true)
                        await self.waitForSync()
                    }
                    if let period = settings.period { try await clock.sleep(for: period) }
                    else { return }
                }
            } catch is CancellationError {} catch {
                await self?.report(error, path: "")
            }
        }
    }
}
