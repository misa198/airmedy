import Foundation
import Observation

/// Desktop `frontend/src/stores/search.ts`: debounced input, versioned requests, and a refresh
/// that re-runs the current query without replacing visible results with a loading state.
@MainActor
@Observable
final class SearchModel {
    nonisolated static let debounce: Duration = .milliseconds(300)

    private(set) var query = ""
    private(set) var results: SearchResults?
    private(set) var loading = false
    private(set) var failed = false
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var version = 0
    private let debounce: Duration

    init(debounce: Duration = SearchModel.debounce) {
        self.debounce = debounce
    }

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func search(_ text: String, using fetch: @escaping @Sendable (String) async throws -> SearchResults) {
        query = text
        request?.cancel()
        version += 1
        let current = version
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty else {
            results = nil
            loading = false
            failed = false
            request = nil
            return
        }
        loading = true
        let debounce = self.debounce
        request = Task { [weak self] in
            do { try await Task.sleep(for: debounce) } catch { return }
            await self?.run(trimmed, version: current, fetch: fetch)
        }
    }

    func refresh(using fetch: @escaping @Sendable (String) async throws -> SearchResults) async {
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty else { return }
        request?.cancel()
        version += 1
        let current = version
        let task = Task { [weak self] in
            guard let self else { return }
            await self.run(trimmed, version: current, fetch: fetch)
        }
        request = task
        await task.value
    }

    func clear() {
        request?.cancel()
        request = nil
        version += 1
        query = ""
        results = nil
        loading = false
        failed = false
    }

    private func run(_ text: String, version current: Int,
                     fetch: @escaping @Sendable (String) async throws -> SearchResults) async {
        do {
            let value = try await fetch(text)
            guard current == version, !Task.isCancelled else { return }
            results = value
            failed = false
        } catch is CancellationError {
            return
        } catch {
            guard current == version, !Task.isCancelled else { return }
            results = nil
            failed = true
        }
        if current == version { loading = false }
    }

    isolated deinit { request?.cancel() }
}
