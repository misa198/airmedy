import Foundation

typealias ArtistArtworkDownload = @Sendable (URL, [String]) async throws -> Data

nonisolated struct ArtistArtworkSource: Sendable {
    let providerID: String
    let url: URL
}

nonisolated struct ArtistArtworkState: Sendable {
    let name: String
    let key: String?
    let attempted: Bool
}

nonisolated protocol ArtistArtworkRepository: Sendable {
    func artistArtworkState(id: String) async throws -> ArtistArtworkState?
    func finishArtistArtwork(id: String, name: String, key: String?, source: ArtistArtworkSource?) async throws
    func saveManualArtistArtwork(id: String, key: String) async throws
}

nonisolated protocol ArtistArtworkCache: Sendable {
    func validateArtistArtwork(_ data: Data) async throws
    /// Returns false for invalid image data. Storage failures propagate.
    func registerArtistArtwork(_ data: Data, register: @Sendable (String) async throws -> Void) async throws -> Bool
}

nonisolated enum ArtistArtworkEditError: Error {
    case unavailable, invalidQuery, invalidImage, missingArtist
}

actor ArtistArtworkLookup {
    private let repository: any ArtistArtworkRepository
    private let cache: any ArtistArtworkCache
    private let plugins: ArtistArtworkPluginService
    private let download: ArtistArtworkDownload
    private let report: @Sendable (String) -> Void
    private let trace: (@Sendable (String) -> Void)?
    private let queryProviders: Bool
    private var pending: [String] = []
    private var active: [String: Task<Void, Never>] = [:]
    private var waiters: [String: [UUID: CheckedContinuation<String?, Never>]] = [:]
    private var observers: [String: [UUID: AsyncStream<Void>.Continuation]] = [:]
    private var failedWrites: Set<String> = []
    private var stopped = false

    init(repository: any ArtistArtworkRepository, cache: any ArtistArtworkCache, plugins: ArtistArtworkPluginService,
         download: @escaping ArtistArtworkDownload, report: @escaping @Sendable (String) -> Void,
         queryProviders: Bool = true, trace: (@Sendable (String) -> Void)? = nil) {
        self.repository = repository
        self.cache = cache
        self.plugins = plugins
        self.download = download
        self.report = report
        self.queryProviders = queryProviders
        self.trace = trace
    }

    func storedKey(id: String) async -> String? {
        do {
            return try await repository.artistArtworkState(id: id)?.key
        } catch {
            if !Task.isCancelled { report("Could not read artist artwork: \(error.localizedDescription)") }
            return nil
        }
    }

    func updates(id: String) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard !stopped else {
            continuation.finish()
            return stream
        }
        let token = UUID()
        observers[id, default: [:]][token] = continuation
        continuation.yield(())
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id: id, token: token) }
        }
        return stream
    }

    private func removeObserver(id: String, token: UUID) {
        observers[id]?.removeValue(forKey: token)
        if observers[id]?.isEmpty == true { observers[id] = nil }
    }

    func searchArtwork(name: String) async throws -> ArtistArtworkSearch {
        guard !stopped, queryProviders else { throw ArtistArtworkEditError.unavailable }
        return try await plugins.searchArtwork(name: name, report: report)
    }

    func downloadArtwork(_ result: ArtistArtworkSearchResult) async throws -> Data {
        guard !stopped, queryProviders else { throw ArtistArtworkEditError.unavailable }
        let data = try await download(result.candidate.imageURL, result.imageHosts)
        try Task.checkCancellation()
        try await cache.validateArtistArtwork(data)
        return data
    }

    func saveManualArtwork(id: String, data: Data) async throws {
        guard !stopped else { throw ArtistArtworkEditError.unavailable }
        let saved = try await cache.registerArtistArtwork(data) { [repository] key in
            try await repository.saveManualArtistArtwork(id: id, key: key)
        }
        guard saved else { throw ArtistArtworkEditError.invalidImage }
        artworkChanged(id: id)
    }

    private func artworkChanged(id: String) {
        if let updates = observers[id] {
            for update in updates.values { update.yield(()) }
        }
    }

    func ensure(id: String) async -> String? {
        trace?("artist artwork lookup requested artist_id=\(id)")
        do {
            try Task.checkCancellation()
            let state = stopped ? nil : try await repository.artistArtworkState(id: id)
            try Task.checkCancellation()
            let reason: String?
            if stopped { reason = "shutdown" }
            else if state == nil { reason = "missing_artist" }
            else if state?.key != nil { reason = "saved_artwork" }
            else if state?.attempted == true { reason = "already_attempted" }
            else if !queryProviders { reason = "providers_disabled" }
            else if failedWrites.contains(id) { reason = "previous_storage_error" }
            else if LibraryPolicy.normalizationKey(state?.name ?? "").isEmpty { reason = "empty_artist_name" }
            else if try await plugins.automaticFetchEnabled() == false { reason = "automatic_fetch_disabled" }
            else { reason = nil }
            if let reason {
                trace?("artist artwork lookup skipped artist_id=\(id) reason=\(reason)")
                return state?.key
            }
        } catch is CancellationError {
            trace?("artist artwork lookup cancelled artist_id=\(id) stage=before_queue")
            return nil
        } catch {
            if !Task.isCancelled { report("Could not read artist artwork: \(error.localizedDescription)") }
            return nil
        }

        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !stopped, !Task.isCancelled else {
                    trace?("artist artwork lookup cancelled artist_id=\(id) stage=before_queue")
                    continuation.resume(returning: nil)
                    return
                }
                if waiters[id] == nil, active[id] == nil {
                    pending.append(id)
                    trace?("artist artwork lookup queued artist_id=\(id)")
                } else {
                    trace?("artist artwork lookup joined artist_id=\(id)")
                }
                waiters[id, default: [:]][token] = continuation
                startPending()
            }
        } onCancel: {
            Task { await self.removeWaiter(id: id, token: token) }
        }
    }

    private func removeWaiter(id: String, token: UUID) {
        guard let waiter = waiters[id]?.removeValue(forKey: token) else { return }
        waiter.resume(returning: nil)
        if waiters[id]?.isEmpty == true {
            waiters[id] = nil
            if active[id] == nil {
                pending.removeAll { $0 == id }
                trace?("artist artwork lookup cancelled artist_id=\(id) stage=queued")
            }
        }
    }

    private func startPending() {
        while !stopped, active.count < 2, !pending.isEmpty {
            let id = pending.removeFirst()
            active[id] = Task {
                let key = await resolve(id: id)
                active[id] = nil
                if key != nil { artworkChanged(id: id) }
                if let requests = waiters.removeValue(forKey: id) {
                    for request in requests.values { request.resume(returning: key) }
                }
                startPending()
            }
        }
    }

    private func resolve(id: String) async -> String? {
        do {
            try Task.checkCancellation()
            guard let state = try await repository.artistArtworkState(id: id) else { return nil }
            if let key = state.key { return key }
            guard !state.attempted, !failedWrites.contains(id),
                  !LibraryPolicy.normalizationKey(state.name).isEmpty else { return nil }
            trace?("artist artwork lookup started artist_id=\(id)")
            let result = try await plugins.resolveArtwork(name: state.name, artistID: id, download: download, report: report) {
                [cache, repository] data, source in
                try await cache.registerArtistArtwork(data) { key in
                    try Task.checkCancellation()
                    try await repository.finishArtistArtwork(id: id, name: state.name, key: key, source: source)
                }
            }
            if case .exhausted = result {
                try Task.checkCancellation()
                try await repository.finishArtistArtwork(id: id, name: state.name, key: nil, source: nil)
            }
            if case .skipped = result {
                trace?("artist artwork lookup skipped artist_id=\(id) reason=no_enabled_providers")
            }
            if case .disabled = result {
                trace?("artist artwork lookup skipped artist_id=\(id) reason=automatic_fetch_disabled")
            }
            return try await repository.artistArtworkState(id: id)?.key
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                failedWrites.insert(id)
                report("Could not finish artist artwork lookup: \(error.localizedDescription)")
            }
            return nil
        }
    }

    func shutdown() async {
        stopped = true
        pending.removeAll()
        for updates in observers.values {
            for update in updates.values { update.finish() }
        }
        observers.removeAll()
        for requests in waiters.values {
            for request in requests.values { request.resume(returning: nil) }
        }
        waiters.removeAll()
        let tasks = Array(active.values)
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }
}
