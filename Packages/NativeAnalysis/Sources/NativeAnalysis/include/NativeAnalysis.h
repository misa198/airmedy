#ifndef NATIVE_ANALYSIS_H
#define NATIVE_ANALYSIS_H

#include <stdint.h>

typedef struct {
    double loudness_lufs, loudness_range, true_peak, rms, crest;
    double spectral_centroid, spectral_rolloff, spectral_flatness, spectral_flux, zcr;
    double tempo, onset_variance;
} NativeAnalysisResult;

// Returns 0 on success; -5 when cancelled. The caller owns the cancellation flag.
int native_analyze(const char *path, NativeAnalysisResult *result, volatile int32_t *cancel, int components);
void native_cancel(volatile int32_t *cancel);

#endif
