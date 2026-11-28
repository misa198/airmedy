import Foundation

nonisolated enum NormalizationMode: String, Codable, Sendable { case track, album }

nonisolated struct GainMetrics: Sendable {
    let loudnessLUFS: Double
    let truePeak: Double?
    let albumAverageLUFS: Double?
}

nonisolated enum NormalizationPolicy {
    static func gain(track: Track, next: Track?, metrics: GainMetrics?, mode: NormalizationMode,
                     target: Double, preventClip: Bool) -> Double {
        guard let metrics else { return 0 }
        let sameAlbum = track.albumID != nil && track.albumID == next?.albumID
        let loudness = mode == .album && sameAlbum ? (metrics.albumAverageLUFS ?? metrics.loudnessLUFS) : metrics.loudnessLUFS
        var gain = target - loudness
        if preventClip, let peak = metrics.truePeak { gain = min(gain, -peak) }
        return gain.isFinite ? gain : 0
    }
}
