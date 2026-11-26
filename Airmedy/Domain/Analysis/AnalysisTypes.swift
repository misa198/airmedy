nonisolated struct AnalysisComponents: OptionSet, Sendable {
    let rawValue: Int
    static let ffmpeg = Self(rawValue: 1)
    static let aubio = Self(rawValue: 2)
    static let all: Self = [.ffmpeg, .aubio]
}

nonisolated struct TrackFeatures: Sendable {
    var loudnessLUFS = 0.0
    var loudnessRange = 0.0
    var truePeak = 0.0
    var rms = 0.0
    var crest = 0.0
    var spectralCentroid = 0.0
    var spectralRolloff = 0.0
    var spectralFlatness = 0.0
    var spectralFlux = 0.0
    var zcr = 0.0
    var tempo = 0.0
    var onsetVariance = 0.0
    var energy: Double?
    var danceability: Double?
    var brightness: Double?
}

nonisolated struct AnalysisPercentile: Sendable {
    let p1: Double
    let p5: Double
    let p50: Double
    let p95: Double
    let p99: Double
}
