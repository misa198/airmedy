import Foundation

nonisolated enum AnalysisMood {
    static let version = 2
    static let names = ["rms", "spectral_centroid", "spectral_flux", "tempo", "crest", "onset_variance", "loudness_range"]

    static func value(_ f: TrackFeatures, _ name: String) -> Double {
        switch name {
        case "rms": f.rms
        case "spectral_centroid": f.spectralCentroid
        case "spectral_flux": f.spectralFlux
        case "tempo": f.tempo
        case "crest": f.crest
        case "onset_variance": f.onsetVariance
        default: f.loudnessRange
        }
    }

    static func percentiles(_ rows: [TrackFeatures]) -> [String: AnalysisPercentile] {
        var result: [String: AnalysisPercentile] = [:]
        for name in names {
            let sorted = rows.map { value($0, name) }.filter(\.isFinite).sorted()
            guard !sorted.isEmpty else { continue }
            func percentile(_ p: Double) -> Double {
                let rank = p * Double(sorted.count - 1)
                let low = Int(rank)
                let high = min(low + 1, sorted.count - 1)
                return sorted[low] + (rank - Double(low)) * (sorted[high] - sorted[low])
            }
            result[name] = AnalysisPercentile(p1: percentile(0.01), p5: percentile(0.05),
                                              p50: percentile(0.5), p95: percentile(0.95), p99: percentile(0.99))
        }
        return result
    }

    static func normalize(_ value: Double, _ percentile: AnalysisPercentile?) -> Double {
        guard let percentile else { return 0.5 }
        let spread = (percentile.p95 - percentile.p5) / 2
        guard spread != 0 else { return 0.5 }
        let clamped = min(max(value, percentile.p1), percentile.p99)
        return 1 / (1 + exp(-2.5 * (clamped - percentile.p50) / spread))
    }

    static func derive(_ f: TrackFeatures, _ p: [String: AnalysisPercentile]) -> (Double, Double, Double) {
        func norm(_ name: String, _ value: Double) -> Double { normalize(value, p[name]) }
        let energy = 0.32 * norm("rms", f.rms)
            + 0.23 * norm("spectral_centroid", f.spectralCentroid)
            + 0.17 * norm("spectral_flux", f.spectralFlux)
            + 0.18 * norm("tempo", min(f.tempo, 180))
            + 0.10 * (1 - norm("crest", f.crest))
        let tempoScore: Double
        switch f.tempo {
        case ...60, 180...: tempoScore = 0
        case ...115: tempoScore = (f.tempo - 60) / 55
        default: tempoScore = (180 - f.tempo) / 65
        }
        let danceability = 0.45 * tempoScore
            + 0.30 * (1 - norm("onset_variance", f.onsetVariance))
            + 0.15 * (1 - norm("crest", f.crest))
            + 0.10 * (1 - norm("loudness_range", f.loudnessRange))
        return (energy, danceability, norm("spectral_centroid", f.spectralCentroid))
    }
}
