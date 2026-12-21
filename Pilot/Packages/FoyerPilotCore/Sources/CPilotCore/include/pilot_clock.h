#ifndef PILOT_CLOCK_H
#define PILOT_CLOCK_H

#include "pilot_bounds.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PilotTime {
    int64_t value;
    int32_t timescale;
    bool valid;
} PilotTime;

typedef struct PilotAudioClockAnchor {
    int32_t sample_rate;
    int64_t anchor_ticks;
    int64_t emitted_samples;
    int64_t discontinuity_threshold_us;
    uint64_t discontinuity_count;
    int64_t max_absorbed_jitter_us;
    uint64_t stamped_frames;
    bool anchored;
} PilotAudioClockAnchor;

/// Overflow-safe rational rescale using 128-bit intermediate arithmetic (round-to-nearest).
PilotTime pilot_rescale_time(int64_t pts, int32_t src_num, int32_t src_den, int32_t dst_timescale);

/// Converts a rational timestamp to microseconds (returns INT64_MIN if invalid denominator).
int64_t pilot_time_to_us(int64_t pts, int32_t src_num, int32_t src_den);

/// Converts microseconds into a target rational timebase.
int64_t pilot_us_to_timebase(int64_t us, int32_t dst_num, int32_t dst_den);

/// Resets the audio sample-count clock anchor for a given sample rate and discontinuity threshold.
void pilot_audio_clock_reset(
    PilotAudioClockAnchor * PILOT_SINGLE anchor,
    int32_t sample_rate,
    int64_t discontinuity_threshold_us
);

/// Stamps an audio frame using emitted sample count anchored to the first valid container PTS.
/// Re-anchors only when container PTS diverges by more than discontinuity_threshold_us.
PilotTime pilot_audio_clock_stamp(
    PilotAudioClockAnchor * PILOT_SINGLE anchor,
    int64_t container_pts_us,
    bool has_container_pts,
    int32_t nb_samples,
    bool * PILOT_SINGLE out_was_discontinuity
);

/// Current anchored timeline position in microseconds.
int64_t pilot_audio_clock_current_us(const PilotAudioClockAnchor * PILOT_SINGLE anchor);

#ifdef __cplusplus
}
#endif

#endif /* PILOT_CLOCK_H */
