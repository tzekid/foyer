#include "pilot_clock.h"

#include <limits.h>

bool pilot_is_bounds_safety_enabled(void) {
#if PILOT_HAS_BOUNDS_SAFETY
    return true;
#else
    return false;
#endif
}

long pilot_c_standard_version(void) {
#if defined(__STDC_VERSION__)
    return __STDC_VERSION__;
#else
    return 0L;
#endif
}

static int64_t pilot_rescale_i128(int64_t value, int64_t num, int64_t den) {
    if (den <= 0 || num <= 0) {
        return INT64_MIN;
    }
    __int128 prod = (__int128)value * (__int128)num;
    __int128 half = (__int128)den / 2;
    __int128 rounded = (prod >= 0) ? ((prod + half) / (__int128)den) : ((prod - half) / (__int128)den);
    if (rounded > (__int128)INT64_MAX) {
        return INT64_MAX;
    }
    if (rounded < (__int128)INT64_MIN) {
        return INT64_MIN;
    }
    return (int64_t)rounded;
}

PilotTime pilot_rescale_time(int64_t pts, int32_t src_num, int32_t src_den, int32_t dst_timescale) {
    PilotTime out = {.value = 0, .timescale = dst_timescale, .valid = false};
    if (src_num <= 0 || src_den <= 0 || dst_timescale <= 0) {
        return out;
    }
    int64_t scaled = pilot_rescale_i128(pts, (int64_t)src_num * (int64_t)dst_timescale, (int64_t)src_den);
    if (scaled == INT64_MIN) {
        return out;
    }
    out.value = scaled;
    out.timescale = dst_timescale;
    out.valid = true;
    return out;
}

int64_t pilot_time_to_us(int64_t pts, int32_t src_num, int32_t src_den) {
    if (src_num <= 0 || src_den <= 0) {
        return INT64_MIN;
    }
    return pilot_rescale_i128(pts, (int64_t)src_num * 1000000LL, (int64_t)src_den);
}

int64_t pilot_us_to_timebase(int64_t us, int32_t dst_num, int32_t dst_den) {
    if (dst_num <= 0 || dst_den <= 0) {
        return INT64_MIN;
    }
    return pilot_rescale_i128(us, (int64_t)dst_den, (int64_t)dst_num * 1000000LL);
}

void pilot_audio_clock_reset(
    PilotAudioClockAnchor * PILOT_SINGLE anchor,
    int32_t sample_rate,
    int64_t discontinuity_threshold_us
) {
    if (!anchor) {
        return;
    }
    anchor->sample_rate = (sample_rate > 0) ? sample_rate : 48000;
    anchor->anchor_ticks = 0;
    anchor->emitted_samples = 0;
    anchor->discontinuity_threshold_us = (discontinuity_threshold_us > 0) ? discontinuity_threshold_us : 100000;
    anchor->discontinuity_count = 0;
    anchor->max_absorbed_jitter_us = 0;
    anchor->stamped_frames = 0;
    anchor->anchored = false;
}

PilotTime pilot_audio_clock_stamp(
    PilotAudioClockAnchor * PILOT_SINGLE anchor,
    int64_t container_pts_us,
    bool has_container_pts,
    int32_t nb_samples,
    bool * PILOT_SINGLE out_was_discontinuity
) {
    if (out_was_discontinuity) {
        *out_was_discontinuity = false;
    }
    PilotTime invalid = {.value = 0, .timescale = 48000, .valid = false};
    if (!anchor || anchor->sample_rate <= 0 || nb_samples < 0) {
        return invalid;
    }

    int32_t sr = anchor->sample_rate;
    if (!anchor->anchored) {
        int64_t start_us = has_container_pts ? container_pts_us : 0;
        anchor->anchor_ticks = pilot_rescale_i128(start_us, (int64_t)sr, 1000000LL);
        anchor->emitted_samples = 0;
        anchor->anchored = true;
    } else if (has_container_pts) {
        int64_t expected_ticks = anchor->anchor_ticks + anchor->emitted_samples;
        int64_t expected_us = pilot_rescale_i128(expected_ticks, 1000000LL, (int64_t)sr);
        int64_t drift_us = container_pts_us - expected_us;
        int64_t abs_drift = (drift_us < 0) ? -drift_us : drift_us;

        if (abs_drift > anchor->discontinuity_threshold_us) {
            anchor->anchor_ticks = pilot_rescale_i128(container_pts_us, (int64_t)sr, 1000000LL);
            anchor->emitted_samples = 0;
            anchor->discontinuity_count += 1;
            if (out_was_discontinuity) {
                *out_was_discontinuity = true;
            }
        } else if (abs_drift > anchor->max_absorbed_jitter_us) {
            anchor->max_absorbed_jitter_us = abs_drift;
        }
    }

    PilotTime stamped = {
        .value = anchor->anchor_ticks + anchor->emitted_samples,
        .timescale = sr,
        .valid = true,
    };
    anchor->emitted_samples += (int64_t)nb_samples;
    anchor->stamped_frames += 1;
    return stamped;
}

int64_t pilot_audio_clock_current_us(const PilotAudioClockAnchor * PILOT_SINGLE anchor) {
    if (!anchor || !anchor->anchored || anchor->sample_rate <= 0) {
        return 0;
    }
    return pilot_rescale_i128(
        anchor->anchor_ticks + anchor->emitted_samples,
        1000000LL,
        (int64_t)anchor->sample_rate
    );
}
