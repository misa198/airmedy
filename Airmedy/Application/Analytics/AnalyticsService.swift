import Foundation

nonisolated struct AnalyticsService: Sendable {
    let repository: any AnalyticsRepository
    var now: @Sendable () -> Date = { Date() }

    func libraryInsights(range: ListeningRange) async throws -> LibraryInsights {
        try await repository.libraryInsights(range: range, now: now())
    }

    func listeningInsights(range: ListeningRange, source: ListeningSource) async throws -> ListeningInsights {
        try await repository.listeningInsights(range: range, source: source, now: now())
    }
}
