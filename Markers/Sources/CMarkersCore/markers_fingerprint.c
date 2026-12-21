#include "markers_fingerprint.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#define MARKERS_NUM_BANDS 33
#define MARKERS_NUM_BITS 32
#define MARKERS_MAX_TOP_LAGS 24

bool markers_is_bounds_safety_enabled(void) {
#if MARKERS_HAS_BOUNDS_SAFETY
    return true;
#else
    return false;
#endif
}

long markers_c_standard_version(void) {
#if defined(__STDC_VERSION__)
    return __STDC_VERSION__;
#else
    return 0L;
#endif
}

size_t markers_estimate_frame_count(size_t sample_count, int32_t sample_rate) {
    if (sample_count == 0 || sample_rate < 4000) {
        return 0;
    }
    double duration_sec = (double)sample_count / (double)sample_rate;
    size_t resampled = (size_t)floor(duration_sec * (double)MARKERS_CANONICAL_SAMPLE_RATE);
    if (resampled < MARKERS_FRAME_SIZE) {
        return 0;
    }
    size_t raw_frames = 1 + (resampled - MARKERS_FRAME_SIZE) / MARKERS_HOP_SIZE;
    // Differential fingerprint needs n and n-1, yielding raw_frames - 1 hashes (min 0).
    return (raw_frames > 1) ? (raw_frames - 1) : 0;
}

/// Windowed-sinc anti-aliased resampler to MARKERS_CANONICAL_SAMPLE_RATE (5000 Hz).
static size_t resample_to_canonical(
    const float * MARKERS_COUNTED_BY(in_count) in_samples,
    size_t in_count,
    int32_t in_rate,
    float * MARKERS_COUNTED_BY(out_cap) out_samples,
    size_t out_cap
) {
    if (!in_samples || !out_samples || in_count == 0 || in_rate < 4000 || out_cap == 0) {
        return 0;
    }

    if (in_rate == MARKERS_CANONICAL_SAMPLE_RATE) {
        size_t n = (in_count < out_cap) ? in_count : out_cap;
        for (size_t i = 0; i < n; i++) {
            out_samples[i] = in_samples[i];
        }
        return n;
    }

    double ratio = (double)in_rate / (double)MARKERS_CANONICAL_SAMPLE_RATE;
    size_t out_len = (size_t)floor((double)in_count / ratio);
    if (out_len > out_cap) {
        out_len = out_cap;
    }

    // Cutoff at 0.44 * min(in_rate, canonical_rate) prevents aliasing into 300..2000 Hz.
    double fc = (ratio > 1.0) ? (0.44 / ratio) : 0.44;
    int half_taps = (ratio > 1.0) ? (int)ceil(3.0 * ratio) : 4;
    if (half_taps > 24) {
        half_taps = 24;
    }

    for (size_t o = 0; o < out_len; o++) {
        double center = ((double)o + 0.5) * ratio - 0.5;
        int64_t c_idx = (int64_t)llround(center);
        double acc = 0.0;
        double wsum = 0.0;

        int64_t k_start = c_idx - half_taps;
        int64_t k_end = c_idx + half_taps;
        if (k_start < 0) k_start = 0;
        if (k_end >= (int64_t)in_count) k_end = (int64_t)in_count - 1;

        for (int64_t k = k_start; k <= k_end; k++) {
            double x = (double)k - center;
            double sinc_arg = 2.0 * fc * x;
            double s = (fabs(sinc_arg) < 1e-9) ? 1.0 : (sin(M_PI * sinc_arg) / (M_PI * sinc_arg));
            // Hann window over [-half_taps, +half_taps]
            double u = x / (double)(half_taps + 1);
            double win = 0.5 * (1.0 + cos(M_PI * u));
            double w = s * win;
            acc += (double)in_samples[(size_t)k] * w;
            wsum += w;
        }
        out_samples[o] = (wsum > 1e-12) ? (float)(acc / wsum) : 0.0f;
    }
    return out_len;
}

/// In-place radix-2 Cooley-Tukey FFT for N = MARKERS_FRAME_SIZE (2048).
static void fft_radix2_2048(
    float * MARKERS_COUNTED_BY(n) re,
    float * MARKERS_COUNTED_BY(n) im,
    size_t n
) {
    // Bit-reversal permutation
    size_t j = 0;
    for (size_t i = 1; i < n; i++) {
        size_t bit = n >> 1;
        while ((j & bit) != 0) {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if (i < j) {
            float tr = re[i]; re[i] = re[j]; re[j] = tr;
            float ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }

    // Butterfly stages
    for (size_t len = 2; len <= n; len <<= 1) {
        double ang = -2.0 * M_PI / (double)len;
        float wlen_r = (float)cos(ang);
        float wlen_i = (float)sin(ang);
        size_t half = len >> 1;

        for (size_t i = 0; i < n; i += len) {
            float wr = 1.0f;
            float wi = 0.0f;
            for (size_t k = 0; k < half; k++) {
                size_t u_idx = i + k;
                size_t v_idx = i + k + half;
                float vr = re[v_idx] * wr - im[v_idx] * wi;
                float vi = re[v_idx] * wi + im[v_idx] * wr;
                re[v_idx] = re[u_idx] - vr;
                im[v_idx] = im[u_idx] - vi;
                re[u_idx] += vr;
                im[u_idx] += vi;
                float nwr = wr * wlen_r - wi * wlen_i;
                wi = wr * wlen_i + wi * wlen_r;
                wr = nwr;
            }
        }
    }
}

size_t markers_extract_fingerprints(
    const float * MARKERS_COUNTED_BY(sample_count) mono_samples,
    size_t sample_count,
    int32_t sample_rate,
    uint32_t * MARKERS_COUNTED_BY(frame_capacity) out_hashes,
    uint8_t * MARKERS_COUNTED_BY(frame_capacity) out_active,
    size_t frame_capacity,
    double * MARKERS_SINGLE out_hop_seconds
) {
    if (out_hop_seconds) {
        *out_hop_seconds = (double)MARKERS_HOP_SIZE / (double)MARKERS_CANONICAL_SAMPLE_RATE;
    }
    if (!mono_samples || !out_hashes || !out_active || sample_count == 0 || sample_rate < 4000 || frame_capacity == 0) {
        return 0;
    }

    size_t est_frames = markers_estimate_frame_count(sample_count, sample_rate);
    if (est_frames == 0) {
        return 0;
    }

    double duration_sec = (double)sample_count / (double)sample_rate;
    size_t resampled_cap = (size_t)ceil(duration_sec * (double)MARKERS_CANONICAL_SAMPLE_RATE) + 4;
    float * MARKERS_BIDI_INDEXABLE pcm = malloc(resampled_cap * sizeof(float));
    if (!pcm) {
        return 0;
    }

    size_t pcm_len = resample_to_canonical(mono_samples, sample_count, sample_rate, pcm, resampled_cap);
    if (pcm_len < MARKERS_FRAME_SIZE + MARKERS_HOP_SIZE) {
        free(pcm);
        return 0;
    }

    // Global RMS for adaptive silence floor (prevents matching quiet room-tone / dead air).
    double total_sq = 0.0;
    for (size_t i = 0; i < pcm_len; i++) {
        double v = (double)pcm[i];
        total_sq += v * v;
    }
    double global_rms = sqrt(total_sq / (double)pcm_len);
    double silence_rms_floor = 1e-4;
    if (global_rms * 0.015 > silence_rms_floor) {
        silence_rms_floor = global_rms * 0.015;
    }

    // Precompute Hann window
    float hann[MARKERS_FRAME_SIZE];
    for (size_t i = 0; i < MARKERS_FRAME_SIZE; i++) {
        hann[i] = 0.5f * (1.0f - cosf((float)(2.0 * M_PI * (double)i / (double)(MARKERS_FRAME_SIZE - 1))));
    }

    // Precompute 33 logarithmically spaced band edges spanning 300 Hz .. 2000 Hz.
    size_t band_lo[MARKERS_NUM_BANDS];
    size_t band_hi[MARKERS_NUM_BANDS];
    const double f_min = 300.0;
    const double f_max = 2000.0;
    const double bin_hz = (double)MARKERS_CANONICAL_SAMPLE_RATE / (double)MARKERS_FRAME_SIZE;

    for (size_t m = 0; m < MARKERS_NUM_BANDS; m++) {
        double f0 = f_min * pow(f_max / f_min, (double)m / (double)MARKERS_NUM_BANDS);
        double f1 = f_min * pow(f_max / f_min, (double)(m + 1) / (double)MARKERS_NUM_BANDS);
        size_t lo = (size_t)floor(f0 / bin_hz);
        size_t hi = (size_t)ceil(f1 / bin_hz);
        if (hi <= lo) hi = lo + 1;
        if (hi > MARKERS_FRAME_SIZE / 2) hi = MARKERS_FRAME_SIZE / 2;
        if (lo >= hi) lo = hi - 1;
        band_lo[m] = lo;
        band_hi[m] = hi;
    }

    size_t raw_frames = 1 + (pcm_len - MARKERS_FRAME_SIZE) / MARKERS_HOP_SIZE;
    size_t out_frames = (raw_frames > 1) ? (raw_frames - 1) : 0;
    if (out_frames > frame_capacity) {
        out_frames = frame_capacity;
    }

    float re[MARKERS_FRAME_SIZE];
    float im[MARKERS_FRAME_SIZE];
    float prev_log_e[MARKERS_NUM_BANDS] = {0};
    float cur_log_e[MARKERS_NUM_BANDS] = {0};
    bool prev_rms_ok = false;

    size_t written = 0;
    for (size_t f = 0; f < raw_frames && written < out_frames; f++) {
        size_t base = f * MARKERS_HOP_SIZE;

        // Compute frame mean (DC removal) and RMS
        double mean = 0.0;
        for (size_t k = 0; k < MARKERS_FRAME_SIZE; k++) {
            mean += (double)pcm[base + k];
        }
        mean /= (double)MARKERS_FRAME_SIZE;

        double sq = 0.0;
        for (size_t k = 0; k < MARKERS_FRAME_SIZE; k++) {
            double centered = (double)pcm[base + k] - mean;
            sq += centered * centered;
            re[k] = (float)centered * hann[k];
            im[k] = 0.0f;
        }
        double frame_rms = sqrt(sq / (double)MARKERS_FRAME_SIZE);
        bool rms_ok = (frame_rms >= silence_rms_floor);

        fft_radix2_2048(re, im, MARKERS_FRAME_SIZE);

        double total_band_e = 0.0;
        double band_e[MARKERS_NUM_BANDS];
        for (size_t m = 0; m < MARKERS_NUM_BANDS; m++) {
            double e = 0.0;
            for (size_t b = band_lo[m]; b < band_hi[m]; b++) {
                double rr = (double)re[b];
                double ii = (double)im[b];
                e += rr * rr + ii * ii;
            }
            band_e[m] = e;
            total_band_e += e;
        }
        // Relative spectral floor (-50 dB below total in-band energy) suppresses side-lobe leakage
        // so stationary tones stay flat while preserving exact scale invariance across gain shifts.
        double rel_floor = total_band_e * 1e-5 + 1e-18;
        for (size_t m = 0; m < MARKERS_NUM_BANDS; m++) {
            cur_log_e[m] = logf((float)(band_e[m] + rel_floor));
        }

        // Guard against pure sub-300Hz hum where perceptual 300..2000Hz band carries negligible energy.
        double frame_power = sq * (double)MARKERS_FRAME_SIZE;
        bool inband_ok = rms_ok && (total_band_e > 1e-10) && (total_band_e > frame_power * 1e-5);

        if (f > 0) {
            uint32_t hash = 0;
            double spectral_delta = 0.0;
            for (size_t m = 0; m < MARKERS_NUM_BITS; m++) {
                float cur_diff = cur_log_e[m] - cur_log_e[m + 1];
                float prev_diff = prev_log_e[m] - prev_log_e[m + 1];
                float hk = cur_diff - prev_diff;
                if (hk > 0.0f) {
                    hash |= (1u << m);
                }
                spectral_delta += fabs((double)(cur_log_e[m] - prev_log_e[m]));
            }
            double mean_band_delta = spectral_delta / (double)MARKERS_NUM_BITS;

            // Reject stationary single/multi-tone drones whose log-spectrum barely changes frame-to-frame.
            bool dynamic_ok = (mean_band_delta >= 0.05);
            out_hashes[written] = hash;
            out_active[written] = (uint8_t)((inband_ok && prev_rms_ok && dynamic_ok) ? 1u : 0u);
            written++;
        }

        for (size_t m = 0; m < MARKERS_NUM_BANDS; m++) {
            prev_log_e[m] = cur_log_e[m];
        }
        prev_rms_ok = inband_ok;
    }

    free(pcm);
    return written;
}

/// Extracts interleaved (stride-4) 8-bit LSH slice so narrowband noise or EQ tilt cannot wipe out an entire band.
static inline uint32_t lsh_band_key(uint32_t h, size_t band) {
    uint32_t key = 0;
    for (size_t k = 0; k < 8; k++) {
        uint32_t bit_idx = (uint32_t)(band + k * 4);
        key |= ((h >> bit_idx) & 1u) << k;
    }
    return key;
}
typedef struct LagEval {
    int64_t lag; // j - i
    size_t start_a;
    size_t end_a; // exclusive
    size_t active_pairs;
    double mean_ber;
    double score;
    double temporal_bit_flux;
    bool valid;
} LagEval;

static LagEval evaluate_lag(
    const uint32_t * MARKERS_COUNTED_BY(count_a) hashes_a,
    const uint8_t * MARKERS_COUNTED_BY(count_a) active_a,
    size_t count_a,
    const uint32_t * MARKERS_COUNTED_BY(count_b) hashes_b,
    const uint8_t * MARKERS_COUNTED_BY(count_b) active_b,
    size_t count_b,
    int64_t lag,
    double frame_ber_threshold
) {
    LagEval res = {0};
    res.lag = lag;
    res.mean_ber = 0.5;

    int64_t i_start = (lag < 0) ? -lag : 0;
    int64_t i_end_a = (int64_t)count_a;
    int64_t i_end_b = (int64_t)count_b - lag;
    int64_t i_end = (i_end_a < i_end_b) ? i_end_a : i_end_b;
    if (i_end <= i_start) {
        return res;
    }

    // Kadane maximum-scoring contiguous segment along diagonal (i, i + lag).
    double cur_score = 0.0;
    int64_t cur_start = i_start;
    double best_score = 0.0;
    int64_t best_start = i_start;
    int64_t best_end = i_start;

    for (int64_t i = i_start; i < i_end; i++) {
        size_t ia = (size_t)i;
        size_t ib = (size_t)(i + lag);
        double delta = 0.0;
        if (active_a[ia] && active_b[ib]) {
            uint32_t x = hashes_a[ia] ^ hashes_b[ib];
            double ber = (double)__builtin_popcount(x) / 32.0;
            delta = frame_ber_threshold - ber;
        } else {
            // Penalize silence so quiet spans cannot fraudulently bridge or extend matches.
            delta = -0.22;
        }

        if (cur_score + delta <= 0.0) {
            cur_score = 0.0;
            cur_start = i + 1;
        } else {
            cur_score += delta;
            if (cur_score > best_score) {
                best_score = cur_score;
                best_start = cur_start;
                best_end = i + 1;
            }
        }
    }

    if (best_score <= 0.0 || best_end <= best_start) {
        return res;
    }

    // Trim leading & trailing inactive or above-threshold frames for crisp excerpt boundaries.
    while (best_start < best_end) {
        size_t ia = (size_t)best_start;
        size_t ib = (size_t)(best_start + lag);
        if (!active_a[ia] || !active_b[ib]) {
            best_start++;
            continue;
        }
        double ber = (double)__builtin_popcount(hashes_a[ia] ^ hashes_b[ib]) / 32.0;
        if (ber > frame_ber_threshold) {
            best_start++;
            continue;
        }
        break;
    }
    while (best_end > best_start) {
        size_t ia = (size_t)(best_end - 1);
        size_t ib = (size_t)(best_end - 1 + lag);
        if (!active_a[ia] || !active_b[ib]) {
            best_end--;
            continue;
        }
        double ber = (double)__builtin_popcount(hashes_a[ia] ^ hashes_b[ib]) / 32.0;
        if (ber > frame_ber_threshold) {
            best_end--;
            continue;
        }
        break;
    }

    if (best_end <= best_start) {
        return res;
    }

    // Compute exact statistics over trimmed matched span.
    size_t active_pairs = 0;
    double ber_sum = 0.0;
    size_t flux_pairs = 0;
    double flux_sum = 0.0;

    for (int64_t i = best_start; i < best_end; i++) {
        size_t ia = (size_t)i;
        size_t ib = (size_t)(i + lag);
        if (active_a[ia] && active_b[ib]) {
            ber_sum += (double)__builtin_popcount(hashes_a[ia] ^ hashes_b[ib]) / 32.0;
            active_pairs++;
            if (i > best_start && active_a[ia - 1]) {
                flux_sum += (double)__builtin_popcount(hashes_a[ia] ^ hashes_a[ia - 1]) / 32.0;
                flux_pairs++;
            }
        }
    }

    if (active_pairs == 0) {
        return res;
    }

    res.start_a = (size_t)best_start;
    res.end_a = (size_t)best_end;
    res.active_pairs = active_pairs;
    res.mean_ber = ber_sum / (double)active_pairs;
    res.score = best_score;
    res.temporal_bit_flux = (flux_pairs > 0) ? (flux_sum / (double)flux_pairs) : 0.0;
    res.valid = true;
    return res;
}

MarkersMatchOutput markers_match_fingerprints(
    const uint32_t * MARKERS_COUNTED_BY(count_a) hashes_a,
    const uint8_t * MARKERS_COUNTED_BY(count_a) active_a,
    size_t count_a,
    const uint32_t * MARKERS_COUNTED_BY(count_b) hashes_b,
    const uint8_t * MARKERS_COUNTED_BY(count_b) active_b,
    size_t count_b,
    double hop_seconds,
    const MarkersMatchParams * MARKERS_SINGLE params
) {
    MarkersMatchOutput out = {0};
    out.status = MARKERS_STATUS_REJECTED_INVALID_INPUT;
    out.mean_ber = 0.5;
    out.background_ber = 0.5;

    if (!hashes_a || !active_a || !hashes_b || !active_b || !params || count_a == 0 || count_b == 0 || hop_seconds <= 0.0) {
        return out;
    }

    double min_dur = (params->min_duration_seconds > 0.0) ? params->min_duration_seconds : 15.0;
    double max_dur = (params->max_duration_seconds > min_dur) ? params->max_duration_seconds : 180.0;
    double max_ber = (params->max_mean_ber > 0.0) ? params->max_mean_ber : 0.30;
    double frame_thresh = (params->frame_ber_threshold > 0.0) ? params->frame_ber_threshold : 0.34;
    double min_conf = (params->min_confidence > 0.0) ? params->min_confidence : 0.55;
    double min_active_ratio = (params->min_active_ratio > 0.0) ? params->min_active_ratio : 0.70;
    double min_flux = (params->min_temporal_bit_flux > 0.0) ? params->min_temporal_bit_flux : 0.12;

    size_t min_frames = (size_t)ceil(min_dur / hop_seconds);
    if (count_a < min_frames || count_b < min_frames) {
        out.status = MARKERS_STATUS_REJECTED_TOO_SHORT;
        return out;
    }

    size_t active_cnt_a = 0;
    for (size_t i = 0; i < count_a; i++) {
        if (active_a[i]) active_cnt_a++;
    }
    size_t active_cnt_b = 0;
    for (size_t j = 0; j < count_b; j++) {
        if (active_b[j]) active_cnt_b++;
    }
    if (active_cnt_a < min_frames || active_cnt_b < min_frames) {
        out.status = MARKERS_STATUS_REJECTED_INSUFFICIENT_SIGNAL;
        return out;
    }

    // 4x8-bit LSH inverted index on sequence B for O(M_A + M_B) noise-tolerant lag voting.
    // 4 bands * 256 buckets = 1024 buckets.
    enum { NUM_BUCKETS = 4 * 256 };
    size_t bucket_counts[NUM_BUCKETS] = {0};
    for (size_t j = 0; j < count_b; j++) {
        if (!active_b[j]) continue;
        uint32_t h = hashes_b[j];
        for (size_t band = 0; band < 4; band++) {
            bucket_counts[band * 256 + lsh_band_key(h, band)]++;
        }
    }

    size_t bucket_offsets[NUM_BUCKETS + 1] = {0};
    size_t total_entries = 0;
    for (size_t b = 0; b < NUM_BUCKETS; b++) {
        bucket_offsets[b] = total_entries;
        total_entries += bucket_counts[b];
    }
    bucket_offsets[NUM_BUCKETS] = total_entries;

    uint32_t * MARKERS_BIDI_INDEXABLE postings = malloc((total_entries > 0 ? total_entries : 1) * sizeof(uint32_t));
    size_t num_lags = count_a + count_b + 1;
    uint32_t * MARKERS_BIDI_INDEXABLE lag_votes = calloc(num_lags, sizeof(uint32_t));
    if (!postings || !lag_votes) {
        free(postings);
        free(lag_votes);
        out.status = MARKERS_STATUS_ERR_ALLOC;
        return out;
    }

    size_t cursor[NUM_BUCKETS];
    for (size_t b = 0; b < NUM_BUCKETS; b++) {
        cursor[b] = bucket_offsets[b];
    }
    for (size_t j = 0; j < count_b; j++) {
        if (!active_b[j]) continue;
        uint32_t h = hashes_b[j];
        for (size_t band = 0; band < 4; band++) {
            size_t bk = band * 256 + lsh_band_key(h, band);
            postings[cursor[bk]++] = (uint32_t)j;
        }
    }

    // Cap per-bucket fan-out so degenerate/repetitive 8-bit values cannot drown out real votes.
    size_t max_bucket_fanout = (count_b / 4 > 64) ? (count_b / 4) : 64;
    if (max_bucket_fanout > 512) max_bucket_fanout = 512;

    for (size_t i = 0; i < count_a; i++) {
        if (!active_a[i]) continue;
        uint32_t h = hashes_a[i];
        for (size_t band = 0; band < 4; band++) {
            size_t bk = band * 256 + lsh_band_key(h, band);
            size_t len = bucket_counts[bk];
            if (len == 0 || len > max_bucket_fanout) continue;
            size_t start = bucket_offsets[bk];
            for (size_t p = 0; p < len; p++) {
                size_t j = (size_t)postings[start + p];
                size_t lag_idx = j + count_a - i;
                if (lag_idx < num_lags) {
                    lag_votes[lag_idx] += 1;
                }
            }
        }
    }

    // Select top distinct candidate lags separated by >= 3 frames.
    int64_t candidate_lags[MARKERS_MAX_TOP_LAGS];
    uint32_t candidate_votes[MARKERS_MAX_TOP_LAGS];
    size_t num_candidates = 0;

    for (size_t idx = 0; idx < num_lags; idx++) {
        uint32_t v = lag_votes[idx];
        if (v < 4) continue;
        int64_t lag = (int64_t)idx - (int64_t)count_a;

        // Merge with an existing nearby candidate within +/- 2 frames
        bool merged = false;
        for (size_t c = 0; c < num_candidates; c++) {
            int64_t diff = lag - candidate_lags[c];
            if (diff >= -2 && diff <= 2) {
                if (v > candidate_votes[c]) {
                    candidate_lags[c] = lag;
                    candidate_votes[c] = v;
                }
                merged = true;
                break;
            }
        }
        if (merged) continue;

        if (num_candidates < MARKERS_MAX_TOP_LAGS) {
            candidate_lags[num_candidates] = lag;
            candidate_votes[num_candidates] = v;
            num_candidates++;
        } else {
            size_t min_c = 0;
            for (size_t c = 1; c < num_candidates; c++) {
                if (candidate_votes[c] < candidate_votes[min_c]) {
                    min_c = c;
                }
            }
            if (v > candidate_votes[min_c]) {
                candidate_lags[min_c] = lag;
                candidate_votes[min_c] = v;
            }
        }
    }

    free(postings);
    free(lag_votes);

    if (num_candidates == 0) {
        out.status = MARKERS_STATUS_REJECTED_NO_MATCH;
        return out;
    }

    // Evaluate each top candidate (plus +/- 1 frame refinement) with exact Hamming Kadane alignment.
    LagEval best = {0};
    best.mean_ber = 0.5;
    double best_bg_ber = 0.50;

    for (size_t c = 0; c < num_candidates; c++) {
        for (int64_t off = -1; off <= 1; off++) {
            int64_t lag = candidate_lags[c] + off;
            LagEval ev = evaluate_lag(
                hashes_a, active_a, count_a,
                hashes_b, active_b, count_b,
                lag,
                frame_thresh
            );
            if (!ev.valid) continue;
            if (!best.valid || ev.score > best.score) {
                if (best.valid) {
                    int64_t dlag = ev.lag - best.lag;
                    if (dlag < -8 || dlag > 8) {
                        if (best.active_pairs >= min_frames / 2 && best.mean_ber < best_bg_ber) {
                            best_bg_ber = best.mean_ber;
                        }
                    }
                }
                best = ev;
            } else {
                int64_t dlag = ev.lag - best.lag;
                if ((dlag < -8 || dlag > 8) && ev.active_pairs >= min_frames / 2 && ev.mean_ber < best_bg_ber) {
                    best_bg_ber = ev.mean_ber;
                }
            }
        }
    }

    if (!best.valid) {
        out.status = MARKERS_STATUS_REJECTED_NO_MATCH;
        return out;
    }

    size_t span_frames = best.end_a - best.start_a;
    double span_seconds = (double)span_frames * hop_seconds;
    double active_seconds = (double)best.active_pairs * hop_seconds;
    double active_ratio = (span_frames > 0) ? ((double)best.active_pairs / (double)span_frames) : 0.0;

    out.start_frame_a = best.start_a;
    out.end_frame_a = best.end_a;
    out.start_frame_b = (size_t)((int64_t)best.start_a + best.lag);
    out.end_frame_b = (size_t)((int64_t)best.end_a + best.lag);
    out.start_seconds_a = (double)out.start_frame_a * hop_seconds;
    out.end_seconds_a = (double)out.end_frame_a * hop_seconds;
    out.start_seconds_b = (double)out.start_frame_b * hop_seconds;
    out.end_seconds_b = (double)out.end_frame_b * hop_seconds;
    out.active_duration_seconds = active_seconds;
    out.mean_ber = best.mean_ber;
    out.background_ber = best_bg_ber;
    out.temporal_bit_flux = best.temporal_bit_flux;

    // Quality gates
    if (span_seconds < min_dur) {
        out.status = MARKERS_STATUS_REJECTED_TOO_SHORT;
        return out;
    }
    if (active_ratio < min_active_ratio) {
        out.status = MARKERS_STATUS_REJECTED_INSUFFICIENT_SIGNAL;
        return out;
    }
    if (best.temporal_bit_flux < min_flux) {
        out.status = MARKERS_STATUS_REJECTED_LOW_ENTROPY;
        return out;
    }
    if (span_seconds > max_dur) {
        out.status = MARKERS_STATUS_REJECTED_DUPLICATE_WINDOW;
        return out;
    }
    if (params->max_window_coverage > 0.0) {
        size_t shorter = (count_a < count_b) ? count_a : count_b;
        double coverage = (shorter > 0) ? ((double)span_frames / (double)shorter) : 1.0;
        if (coverage >= params->max_window_coverage) {
            out.status = MARKERS_STATUS_REJECTED_DUPLICATE_WINDOW;
            return out;
        }
    }
    if (best.mean_ber > max_ber) {
        out.status = MARKERS_STATUS_REJECTED_NO_MATCH;
        return out;
    }

    // Calibrated confidence combining BER strength, separation over background lag, and active ratio.
    double s_ber = (0.45 - best.mean_ber) / 0.35;
    if (s_ber < 0.0) s_ber = 0.0;
    if (s_ber > 1.0) s_ber = 1.0;

    double margin = best_bg_ber - best.mean_ber;
    double s_margin = margin / 0.14;
    if (s_margin < 0.0) s_margin = 0.0;
    if (s_margin > 1.0) s_margin = 1.0;

    double s_len = (span_seconds - min_dur) / 15.0;
    if (s_len < 0.0) s_len = 0.0;
    if (s_len > 1.0) s_len = 1.0;

    double conf = (0.60 * s_ber + 0.30 * s_margin + 0.10 * s_len) * (0.75 + 0.25 * active_ratio);
    if (conf > 1.0) conf = 1.0;
    if (conf < 0.0) conf = 0.0;
    out.confidence = conf;

    if (conf < min_conf) {
        out.status = MARKERS_STATUS_REJECTED_NO_MATCH;
        return out;
    }

    out.status = MARKERS_STATUS_MATCHED;
    return out;
}
