import Foundation

actor AnalysisService {
    private let repository: any AnalysisRepository
    private let analyzer: any AudioAnalyzer
    private let files: any LibraryFiles
    private let onEnabledChanged: @Sendable (Bool) async -> Void
    private var settings = AnalysisSettings(enabled: false, workers: 2, moodVersion: 0, generation: 0, percentileGeneration: -1)
    private var progress = AnalysisProgress()
    private var subscribers: [UUID: AsyncStream<AnalysisProgress>.Continuation] = [:]
    private var workers: [Task<Void, Never>] = []
    private var inFlight = Set<String>()
    private var runID = UUID()
    private var done = 0
    private var changed = 0
    private var moodTimer: Task<Void, Never>?
    private var startupMood: Task<Void, Never>?
    private var recomputing = false
    private var needsRecompute = false
    private var stopped = false
    private var changingSettings = false

    init(repository: any AnalysisRepository, analyzer: any AudioAnalyzer, files: any LibraryFiles,
         onEnabledChanged: @escaping @Sendable (Bool) async -> Void = { _ in }) {
        self.repository = repository
        self.analyzer = analyzer
        self.files = files
        self.onEnabledChanged = onEnabledChanged
    }

    var maxWorkers: Int { max(1, ProcessInfo.processInfo.activeProcessorCount / 2) }
    func currentSettings() -> AnalysisSettings { settings }
    func currentProgress() -> AnalysisProgress { progress }

    func moodAnalysisEnabled() async throws -> Bool { try await repository.analysisSettings().enabled }

    func moodDensityGrid() async throws -> MoodDensityGrid { try await repository.moodDensityGrid() }

    func updates() -> AsyncStream<AnalysisProgress> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<AnalysisProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        subscribers[id] = continuation
        continuation.yield(progress)
        continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        return stream
    }

    private func removeSubscriber(_ id: UUID) { subscribers.removeValue(forKey: id) }

    private func publish() {
        for continuation in subscribers.values { continuation.yield(progress) }
    }

    func start() async throws {
        stopped = false
        settings = try await repository.analysisSettings()
        await refresh()
        let (_, computedAt) = try await repository.percentiles()
        if settings.generation != settings.percentileGeneration || computedAt == nil || Date().timeIntervalSince(computedAt!) > 24 * 3600 {
            startupMood = Task {
                do { try await self.recomputeMood() }
                catch is CancellationError {}
                catch { self.report(error) }
            }
        }
        if settings.enabled { await startWorkers() }
    }

    func setEnabled(_ enabled: Bool) async throws {
        guard !stopped else { throw CancellationError() }
        guard !changingSettings else { throw LibraryError.busy }
        if settings.enabled == enabled { return }
        changingSettings = true
        defer { changingSettings = false }
        try await repository.saveAnalysisSettings(enabled: enabled, workers: nil)
        settings.enabled = enabled
        await onEnabledChanged(enabled)
        if enabled { await startWorkers() } else { await stopWorkers() }
        await refresh()
    }

    func setWorkerCount(_ count: Int) async throws {
        guard !stopped else { throw CancellationError() }
        guard !changingSettings else { throw LibraryError.busy }
        changingSettings = true
        defer { changingSettings = false }
        let clamped = min(max(count, 1), maxWorkers)
        try await repository.saveAnalysisSettings(enabled: nil, workers: clamped)
        settings.workers = clamped
        if settings.enabled { await stopWorkers(); await startWorkers() }
    }

    func failures() async throws -> [AnalysisFailure] { try await repository.failedAnalysis() }

    func retryFailures() async throws {
        _ = try await repository.retryAnalysis()
        await refresh()
    }

    func libraryChanged() async throws {
        try await repository.markAnalysisChanged()
        changed += 1
        scheduleMood()
        await refresh()
    }

    func shutdown() async {
        stopped = true
        moodTimer?.cancel()
        startupMood?.cancel()
        await stopWorkers()
        await moodTimer?.value
        await startupMood?.value
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    private func startWorkers() async {
        guard workers.isEmpty, !stopped else { return }
        runID = UUID()
        done = 0
        let id = runID
        for _ in 0..<min(max(settings.workers <= 0 ? 2 : settings.workers, 1), maxWorkers) {
            workers.append(Task { await self.worker(id: id) })
        }
        await refresh()
    }

    private func stopWorkers() async {
        runID = UUID()
        let old = workers
        workers = []
        for task in old { task.cancel() }
        for task in old { await task.value }
        inFlight.removeAll()
    }

    private func nextTrack() async throws -> AnalysisTrack? {
        for id in try await repository.pendingAnalysis(limit: 1_000) where !inFlight.contains(id) {
            guard let track = try await repository.analysisTrack(id: id), !track.pending.isEmpty else { continue }
            inFlight.insert(id)
            return track
        }
        return nil
    }

    private func worker(id: UUID) async {
        while !Task.isCancelled && runID == id {
            do {
                guard let track = try await nextTrack() else {
                    try await Task.sleep(for: .milliseconds(500))
                    continue
                }
                defer { inFlight.remove(track.id) }
                var succeeded = false
                do {
                    let result = try await files.withAccess(track.folder) {
                        try await self.analyzer.analyze(path: track.path, components: track.pending)
                    }
                    try Task.checkCancellation()
                    if try await repository.saveFeatures(id: track.id, stamp: (track.size, track.mtime),
                                                         features: result, components: track.pending) {
                        succeeded = true
                        changed += 1
                        scheduleMood()
                    }
                } catch is CancellationError { break }
                catch {
                    // A failed component is resolved until retry or a version change.
                    do { try await repository.failAnalysis(id: track.id, stamp: (track.size, track.mtime), components: track.pending) }
                    catch { break }
                }
                if succeeded { done += 1 }
                await refresh()
            } catch is CancellationError { break }
            catch {
                report(error)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refresh() async {
        do {
            progress = try await repository.analysisProgress(done: done, active: settings.enabled)
            publish()
        } catch { report(error) }
    }

    private func report(_ error: Error) {
        progress.error = error.localizedDescription
        publish()
    }

    private func scheduleMood() {
        moodTimer?.cancel()
        if changed >= 100 {
            changed = 0
            moodTimer = Task {
                do { try await self.recomputeMood() }
                catch is CancellationError {}
                catch { self.report(error) }
            }
        } else {
            moodTimer = Task {
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled {
                    do { try await self.recomputeMood() }
                    catch is CancellationError {}
                    catch { self.report(error) }
                }
            }
        }
    }

    private func recomputeMood() async throws {
        guard !stopped else { return }
        if recomputing { needsRecompute = true; return }
        recomputing = true
        defer {
            recomputing = false
            if needsRecompute && !stopped {
                needsRecompute = false
                moodTimer = Task {
                    do { try await self.recomputeMood() }
                    catch is CancellationError {}
                    catch { self.report(error) }
                }
            }
        }
        let generation = try await repository.analysisSettings().generation
        let rows = try await repository.rawFeatures()
        guard !rows.isEmpty else { return }
        // shortcut: corpus values are loaded at once, stream them if large-library measurements require it.
        let percentiles = AnalysisMood.percentiles(rows.map(\.1))
        let version = max(settings.moodVersion + 1, AnalysisMood.version)
        try await repository.savePercentiles(percentiles, moodVersion: version, generation: generation)
        settings.moodVersion = version
        settings.percentileGeneration = generation
        for offset in stride(from: 0, to: rows.count, by: 256) {
            try Task.checkCancellation()
            let batch = rows[offset..<min(offset + 256, rows.count)].map { id, f in
                let (energy, danceability, brightness) = AnalysisMood.derive(f, percentiles)
                return (id, energy, danceability, brightness)
            }
            guard try await repository.saveMood(batch, version: version, generation: generation) else {
                needsRecompute = true
                return
            }
        }
        changed = 0
    }
}
