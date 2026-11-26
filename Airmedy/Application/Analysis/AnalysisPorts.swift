import Foundation

nonisolated struct AnalysisTrack: Sendable {
    let id: String
    let path: String
    let size: Int64
    let mtime: Int64
    let folder: AccessibleFolder
    let pending: AnalysisComponents
}

nonisolated struct AnalysisFailure: Sendable, Identifiable {
    let id: String
    let title: String
    let path: String
    let components: AnalysisComponents
}

nonisolated struct AnalysisProgress: Sendable {
    enum State: Sendable { case analyzing, done }
    var done = 0
    var total = 0
    var libraryDone = 0
    var libraryTotal = 0
    var failed = 0
    var state: State = .done
    var error: String?
}

nonisolated struct AnalysisSettings: Sendable {
    var enabled: Bool
    var workers: Int
    var moodVersion: Int
    var generation: Int
    var percentileGeneration: Int
}

nonisolated protocol AnalysisRepository: Sendable {
    func analysisSettings() async throws -> AnalysisSettings
    func moodDensityGrid() async throws -> MoodDensityGrid
    func saveAnalysisSettings(enabled: Bool?, workers: Int?) async throws
    func markAnalysisChanged() async throws
    func pendingAnalysis(limit: Int) async throws -> [String]
    func analysisTrack(id: String) async throws -> AnalysisTrack?
    func saveFeatures(id: String, stamp: (Int64, Int64), features: TrackFeatures, components: AnalysisComponents) async throws -> Bool
    func failAnalysis(id: String, stamp: (Int64, Int64), components: AnalysisComponents) async throws
    func analysisProgress(done: Int, active: Bool) async throws -> AnalysisProgress
    func failedAnalysis() async throws -> [AnalysisFailure]
    func retryAnalysis() async throws -> [String]
    func rawFeatures() async throws -> [(String, TrackFeatures)]
    func saveMood(_ values: [(String, Double, Double, Double)], version: Int, generation: Int) async throws -> Bool
    func savePercentiles(_ values: [String: AnalysisPercentile], moodVersion: Int, generation: Int) async throws
    func percentiles() async throws -> ([String: AnalysisPercentile], Date?)
}

nonisolated protocol AudioAnalyzer: Sendable {
    func analyze(path: String, components: AnalysisComponents) async throws -> TrackFeatures
}

