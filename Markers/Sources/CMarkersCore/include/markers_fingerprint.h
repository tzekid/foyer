#ifndef MARKERS_FINGERPRINT_H
#define MARKERS_FINGERPRINT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__has_feature)
#if __has_feature(bounds_safety)
#define MARKERS_HAS_BOUNDS_SAFETY 1
#else
#define MARKERS_HAS_BOUNDS_SAFETY 0
#endif
#else
#define MARKERS_HAS_BOUNDS_SAFETY 0
#endif

#if !defined(__OBJC__) && !defined(__cplusplus) && defined(__has_include)
#if __has_include(<ptrcheck.h>)
#include <ptrcheck.h>
#endif
#endif

#if MARKERS_HAS_BOUNDS_SAFETY
#define MARKERS_COUNTED_BY(N) __counted_by(N)
#define MARKERS_SINGLE __single
#define MARKERS_BIDI_INDEXABLE __bidi_indexable
#else
// GCC's counted_by accepts flexible array members only. Keep the Swift importer
// annotations on Apple Clang and pass explicit sizes on other C23 toolchains.
#if defined(__APPLE__) && defined(__clang__) && __has_attribute(__counted_by__)
#define MARKERS_COUNTED_BY(N) __attribute__((__counted_by__(N)))
#else
#define MARKERS_COUNTED_BY(N)
#endif
#define MARKERS_SINGLE
#define MARKERS_BIDI_INDEXABLE
#endif

#ifdef __cplusplus
extern "C" {
#endif

/// Internal canonical acoustic fingerprint constants (Haitsma-Kalker 33-band log-spectrum).
#define MARKERS_CANONICAL_SAMPLE_RATE 5000
#define MARKERS_FRAME_SIZE 2048
#define MARKERS_HOP_SIZE 256

typedef enum MarkersStatus : int32_t {
    MARKERS_STATUS_MATCHED = 0,
    MARKERS_STATUS_REJECTED_INVALID_INPUT = 1,
    MARKERS_STATUS_REJECTED_TOO_SHORT = 2,
    MARKERS_STATUS_REJECTED_INSUFFICIENT_SIGNAL = 3,
    MARKERS_STATUS_REJECTED_LOW_ENTROPY = 4,
    MARKERS_STATUS_REJECTED_NO_MATCH = 5,
    MARKERS_STATUS_REJECTED_DUPLICATE_WINDOW = 6,
    MARKERS_STATUS_ERR_ALLOC = -1,
} MarkersStatus;

typedef struct MarkersMatchParams {
    double min_duration_seconds;
    double max_duration_seconds;
    double max_mean_ber;             ///< Maximum mean bit error rate across matched frames (e.g. 0.30).
    double frame_ber_threshold;      ///< Per-frame Kadane break-even BER (e.g. 0.34).
    double min_confidence;           ///< Minimum calibrated confidence score in [0, 1] (e.g. 0.55).
    double min_active_ratio;         ///< Minimum fraction of non-silent frames in match (e.g. 0.70).
    double min_temporal_bit_flux;    ///< Minimum average bit-transition rate between adjacent frames (rejects static tones).
    double max_window_coverage;      ///< Reject if matched span covers >= this fraction of the shorter window (0 disables).
} MarkersMatchParams;

typedef struct MarkersMatchOutput {
    MarkersStatus status;
    size_t start_frame_a;
    size_t end_frame_a; ///< Exclusive
    size_t start_frame_b;
    size_t end_frame_b; ///< Exclusive
    double start_seconds_a;
    double end_seconds_a;
    double start_seconds_b;
    double end_seconds_b;
    double active_duration_seconds;
    double mean_ber;
    double background_ber;
    double temporal_bit_flux;
    double confidence;
} MarkersMatchOutput;

/// Runtime confirmation that CMarkersCore was compiled with Clang -fbounds-safety and C23.
bool markers_is_bounds_safety_enabled(void);
long markers_c_standard_version(void);

/// Computes required fingerprint frame capacity for an input mono PCM buffer of `sample_count` at `sample_rate`.
size_t markers_estimate_frame_count(size_t sample_count, int32_t sample_rate);

/// Extracts Haitsma-Kalker 32-bit time-frequency differential fingerprints (300..2000 Hz, 33 log bands)
/// and per-frame activity flags (`out_active[i] = 1` if above adaptive & absolute silence gate, else `0`).
///
/// Accepts arbitrary input sample rates >= 4000 Hz (resamples cleanly to 5000 Hz internal rate)
/// and arbitrary signal gain (log-band differences are scale-invariant).
/// Returns number of frames written, or 0 on invalid input / insufficient samples.
size_t markers_extract_fingerprints(
    const float * MARKERS_COUNTED_BY(sample_count) mono_samples,
    size_t sample_count,
    int32_t sample_rate,
    uint32_t * MARKERS_COUNTED_BY(frame_capacity) out_hashes,
    uint8_t * MARKERS_COUNTED_BY(frame_capacity) out_active,
    size_t frame_capacity,
    double * MARKERS_SINGLE out_hop_seconds
);

/// Matches two Haitsma-Kalker fingerprint sequences via 4x8-bit LSH lag voting + exact Hamming
/// Kadane segment alignment + silence/entropy/duration/background-margin gating.
MarkersMatchOutput markers_match_fingerprints(
    const uint32_t * MARKERS_COUNTED_BY(count_a) hashes_a,
    const uint8_t * MARKERS_COUNTED_BY(count_a) active_a,
    size_t count_a,
    const uint32_t * MARKERS_COUNTED_BY(count_b) hashes_b,
    const uint8_t * MARKERS_COUNTED_BY(count_b) active_b,
    size_t count_b,
    double hop_seconds,
    const MarkersMatchParams * MARKERS_SINGLE params
);

#ifdef __cplusplus
}
#endif

#endif /* MARKERS_FINGERPRINT_H */
