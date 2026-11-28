#include "NativeAnalysis.h"
#include "ffmpeg_analyzer.h"

void native_cancel(volatile int32_t *cancel) { __atomic_store_n(cancel, 1, __ATOMIC_RELAXED); }

int native_analyze(const char *path, NativeAnalysisResult *result, volatile int32_t *cancel, int components) {
    FFAnalysisResult raw;
    int code = ffmpeg_analyze(path, &raw, (volatile int *)cancel, components);
    if (code == 0) {
        *result = (NativeAnalysisResult){raw.loudness_lufs, raw.loudness_range, raw.true_peak,
            raw.rms, raw.crest, raw.spectral_centroid, raw.spectral_rolloff,
            raw.spectral_flatness, raw.spectral_flux, raw.zcr, raw.tempo, raw.onset_variance};
    }
    return code;
}
