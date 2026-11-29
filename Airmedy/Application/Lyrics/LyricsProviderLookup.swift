import Foundation

/// Provider scheduling and ranking (desktop `app/lyrics/provider_lookup.go`).
///
/// At most three providers run at once, each with its own call deadline, inside one lookup
/// budget that ends before the player's 35-second lyric deadline. Results are ordered by format
/// rank, then provider rank — never arrival time. Fetch finishes early once no unfinished
/// provider could beat the best result. A budget timeout returns the best result already
/// received; caller cancellation discards everything. No results plus any failure throws;
/// clean misses return `[]`. Remaining provider tasks are cancelled, not awaited, on return.
nonisolated struct LyricsProviderLookup: Sendable {
    static let concurrency = 3

    private let store: any LyricsPluginStore
    private let readPreferences: @Sendable () async throws -> LyricsPluginPreferences
    private let budget: Duration
    private let callTimeout: Duration
    private let report: (@Sendable (String, String) -> Void)?
    private let trace: (@Sendable (String) -> Void)?

    init(store: any LyricsPluginStore, preferences: @escaping @Sendable () async throws -> LyricsPluginPreferences,
         budget: Duration = .seconds(34), callTimeout: Duration = .seconds(12),
         report: (@Sendable (String, String) -> Void)? = nil,
         trace: (@Sendable (String) -> Void)? = nil) {
        self.store = store
        readPreferences = preferences
        self.budget = budget
        self.callTimeout = callTimeout
        self.report = report
        self.trace = trace
    }

    /// Ranked variants for the track, best first; `[]` when every enabled provider missed.
    func fetch(_ track: LyricsTrackQuery) async throws -> [LyricsSearchResult] {
        try await lookup(operation: "fetch") { try await $0.fetch(track) }
    }

    /// The saved global format order, completed with any format it lacks.
    func formatOrder() async throws -> [LyricsFormat] {
        LyricsPluginPreferences.completing(try await readPreferences().formats)
    }

    /// Manual search: same scheduling and ranking, but collects every result within the budget.
    func search(title: String, artist: String, duration: Int, isrc: String) async throws -> [LyricsSearchResult] {
        try await lookup(operation: "search") {
            try await $0.search(title: title, artist: artist, duration: duration, isrc: isrc)
        }
    }

    private struct Job: Sendable {
        let plugin: LyricsPlugin
        let provider: any LyricsProvider
    }

    private enum Event: Sendable {
        case completed(Int, Result<[LyricsSearchResult], Error>)
        case deadline
    }

    private func lookup(operation: String,
                        query: @escaping @Sendable (any LyricsProvider) async throws -> [LyricsSearchResult])
        async throws -> [LyricsSearchResult] {
        let first = operation == "fetch"
        let preferences: LyricsPluginPreferences
        do {
            preferences = try await readPreferences()
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                report?("lyrics settings load failed operation=\(operation)", error.localizedDescription)
            }
            throw LyricsPluginError("load lyrics settings: \(error.localizedDescription)")
        }
        var jobs: [Job] = []
        var failures: [String] = []
        for preference in preferences.providers {
            try Task.checkCancellation()
            guard preference.enabled else {
                trace?("lyrics provider disabled provider=\(preference.id) operation=\(operation)")
                continue
            }
            let inspection = await store.inspect(id: preference.id)
            guard let provider = inspection.provider else {
                report?("lyrics provider unavailable operation=\(operation) provider=\(preference.id)", inspection.plugin.error)
                failures.append("\(preference.id): \(inspection.plugin.error)")
                continue
            }
            jobs.append(Job(plugin: inspection.plugin, provider: provider))
        }

        var formats = LyricsPluginPreferences.completing(preferences.formats)
        var rank = Dictionary(jobs.enumerated().map { ($0.element.plugin.id, $0.offset) },
                              uniquingKeysWith: { _, last in last })
        func formatRank(_ format: LyricsFormat) -> Int { formats.firstIndex(of: format) ?? formats.count }
        func precedes(_ a: LyricsSearchResult, _ b: LyricsSearchResult) -> Bool {
            let (af, bf) = (formatRank(a.format), formatRank(b.format))
            return af != bf ? af < bf : rank[a.provider, default: .max] < rank[b.provider, default: .max]
        }

        let (events, input) = AsyncStream<Event>.makeStream()
        var tasks: [Task<Void, Never>] = []
        let budget = budget
        let deadline = Task {
            do {
                try await Task.sleep(for: budget)
                input.yield(.deadline)
            } catch {}
        }
        let callTimeout = callTimeout
        let trace = trace
        func launch(_ index: Int) {
            let job = jobs[index]
            trace?("lyrics provider started provider=\(job.plugin.id) operation=\(operation)")
            tasks.append(Task {
                let started = ContinuousClock.now
                let result: Result<[LyricsSearchResult], Error>
                do {
                    result = .success(try await Self.withTimeout(callTimeout) { try await query(job.provider) })
                } catch {
                    if !Task.isCancelled, !(error is CancellationError) {
                        report?("lyrics provider call failed operation=\(operation) provider=\(job.plugin.id)", error.localizedDescription)
                    }
                    result = .failure(error)
                }
                let count = (try? result.get().count) ?? 0
                trace?("lyrics provider completed provider=\(job.plugin.id) operation=\(operation) results=\(count) duration=\(ContinuousClock.now - started)")
                input.yield(.completed(index, result))
            })
        }

        var results: [LyricsSearchResult] = []
        var done = Array(repeating: false, count: jobs.count)
        var next = 0, running = 0, completed = 0
        var iterator = events.makeAsyncIterator()
        func finish() async throws -> [LyricsSearchResult] {
            deadline.cancel()
            tasks.forEach { $0.cancel() }
            input.finish()
            try Task.checkCancellation()
            if !first, !results.isEmpty {
                // Settings can change while manual search waits for providers.
                do {
                    let latest = try await readPreferences()
                    formats = LyricsPluginPreferences.completing(latest.formats)
                    rank = Dictionary(latest.providers.enumerated().map { ($0.element.id, $0.offset) },
                                      uniquingKeysWith: { _, last in last })
                } catch {
                    if !Task.isCancelled, !(error is CancellationError) {
                        report?("lyrics settings reload failed operation=\(operation)", error.localizedDescription)
                    }
                }
                try Task.checkCancellation()
                results.sort(by: precedes)
            }
            if let best = results.first {
                trace?("lyrics provider result selected operation=\(operation) provider=\(best.provider) format=\(best.format.rawValue) results=\(results.count)")
                return results
            }
            trace?("lyrics providers returned no results operation=\(operation) failures=\(failures.count)")
            if failures.isEmpty { return [] }
            throw LyricsPluginError(failures.joined(separator: "\n"))
        }

        while completed < jobs.count {
            while running < Self.concurrency, next < jobs.count {
                launch(next)
                next += 1
                running += 1
            }
            // AsyncStream iteration ends when the caller is cancelled; finish() then throws.
            guard let event = await iterator.next() else { return try await finish() }
            switch event {
            case .deadline:
                if !Task.isCancelled {
                    report?("lyrics lookup timed out operation=\(operation)", "lookup budget exhausted")
                }
                failures.append("lookup timed out")
                return try await finish()
            case .completed(let index, let result):
                running -= 1
                completed += 1
                done[index] = true
                let id = jobs[index].plugin.id
                switch result {
                case .failure(let error):
                    failures.append("\(id): \(error.localizedDescription)")
                case .success(let values):
                    for var value in values {
                        do { try LyricsPolicy.validate(content: value.content) } catch {
                            report?("lyrics provider result rejected operation=\(operation) provider=\(id) format=\(value.format.rawValue)",
                                    error.localizedDescription)
                            failures.append("\(id): \(error.localizedDescription)")
                            continue
                        }
                        value.provider = id
                        if !first { value.providerName = jobs[index].plugin.name }
                        results.append(value)
                    }
                }
                if first, !results.isEmpty {
                    results.sort(by: precedes)
                    let best = results[0]
                    let bestFormat = formatRank(best.format)
                    let bestProvider = rank[best.provider, default: .max]
                    let canImprove = jobs.indices.contains { index in
                        !done[index] && jobs[index].plugin.formats.contains { format in
                            let f = formatRank(format)
                            return f < bestFormat || (f == bestFormat && index < bestProvider)
                        }
                    }
                    if !canImprove { return try await finish() }
                }
            }
        }
        return try await finish()
    }

    static func withTimeout<T: Sendable>(_ timeout: Duration,
                                         _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() ?? nil else { throw LyricsPluginError.timedOut }
            return value
        }
    }
}
