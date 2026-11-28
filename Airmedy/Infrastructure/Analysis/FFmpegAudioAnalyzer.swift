import Foundation
import NativeAnalysis

// The pointer is shared only by the C decoder and the cancellation handler.
nonisolated final class AnalysisCancelFlag: @unchecked Sendable {
    let pointer = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    private let lock = NSLock()
    private var expired = false
    init() { pointer.initialize(to: 0) }
    func cancel(timeout: Bool = false) {
        lock.lock()
        if timeout { expired = true }
        native_cancel(pointer)
        lock.unlock()
    }
    var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return expired }
    deinit { pointer.deinitialize(count: 1); pointer.deallocate() }
}

nonisolated struct FFmpegAudioAnalyzer: AudioAnalyzer {
    @concurrent func analyze(path: String, components: AnalysisComponents) async throws -> TrackFeatures {
        try Task.checkCancellation()
        guard components.rawValue != 0, !path.contains("\0") else { throw CocoaError(.fileReadInvalidFileName) }
        let flag = AnalysisCancelFlag()
        let timeout = Task {
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { flag.cancel(timeout: true) }
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            var result = NativeAnalysisResult()
            let code = path.withCString { native_analyze($0, &result, flag.pointer, Int32(components.rawValue)) }
            try Task.checkCancellation()
            guard code == 0 else {
                if code == -5 && !flag.timedOut { throw CancellationError() }
                throw NSError(domain: "Airmedy.Analysis", code: Int(code),
                              userInfo: [NSLocalizedDescriptionKey: "Audio analysis failed (\(code))"])
            }
            return TrackFeatures(loudnessLUFS: result.loudness_lufs, loudnessRange: result.loudness_range,
                                 truePeak: result.true_peak, rms: result.rms, crest: result.crest,
                                 spectralCentroid: result.spectral_centroid, spectralRolloff: result.spectral_rolloff,
                                 spectralFlatness: result.spectral_flatness, spectralFlux: result.spectral_flux,
                                 zcr: result.zcr, tempo: result.tempo, onsetVariance: result.onset_variance)
        } onCancel: { flag.cancel() }
    }
}
