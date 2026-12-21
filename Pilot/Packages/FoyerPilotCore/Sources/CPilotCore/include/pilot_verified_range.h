#ifndef PILOT_VERIFIED_RANGE_H
#define PILOT_VERIFIED_RANGE_H

#include "pilot_bounds.h"

#ifdef __cplusplus
extern "C" {
#endif

#define PILOT_VERIFIED_MAX_SPANS 256

typedef struct PilotInterval {
    int64_t start;
    int64_t end; ///< Half-open [start, end)
} PilotInterval;

typedef struct PilotVerifiedMap {
    PilotInterval spans[PILOT_VERIFIED_MAX_SPANS];
    size_t count;
    int64_t total_extent;
    bool total_known;
} PilotVerifiedMap;

void pilot_verified_init(
    PilotVerifiedMap * PILOT_SINGLE map,
    int64_t total_extent,
    bool total_known
);

/// Adds and coalesces half-open span [start, end). Returns false if invalid or capacity exhausted.
bool pilot_verified_add(
    PilotVerifiedMap * PILOT_SINGLE map,
    int64_t start,
    int64_t end
);

/// Returns true iff point lies inside at least one verified span [start, end).
bool pilot_verified_contains(
    const PilotVerifiedMap * PILOT_SINGLE map,
    int64_t point
);

/// Returns the end of the contiguous verified span covering from_point, or from_point if in a gap.
int64_t pilot_verified_contiguous_end(
    const PilotVerifiedMap * PILOT_SINGLE map,
    int64_t from_point
);

/// Finds the largest verified point <= target (clamped to end - 1 of prior span).
bool pilot_verified_nearest_before(
    const PilotVerifiedMap * PILOT_SINGLE map,
    int64_t target,
    int64_t * PILOT_SINGLE out_point
);

/// Sum of lengths of all verified spans.
int64_t pilot_verified_total_covered(const PilotVerifiedMap * PILOT_SINGLE map);

#ifdef __cplusplus
}
#endif

#endif /* PILOT_VERIFIED_RANGE_H */
