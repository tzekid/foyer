#include "pilot_verified_range.h"

void pilot_verified_init(
    PilotVerifiedMap * PILOT_SINGLE map,
    int64_t total_extent,
    bool total_known
) {
    if (!map) {
        return;
    }
    map->count = 0;
    map->total_extent = (total_extent > 0) ? total_extent : 0;
    map->total_known = total_known;
}

bool pilot_verified_add(
    PilotVerifiedMap * PILOT_SINGLE map,
    int64_t start,
    int64_t end
) {
    if (!map || start < 0 || end <= start) {
        return false;
    }
    if (map->total_known && end > map->total_extent) {
        end = map->total_extent;
        if (end <= start) {
            return false;
        }
    }

    size_t i = 0;
    while (i < map->count && map->spans[i].end < start) {
        i++;
    }

    int64_t merged_start = start;
    int64_t merged_end = end;
    size_t merge_first = i;
    size_t merge_last = i;

    while (merge_last < map->count && map->spans[merge_last].start <= merged_end) {
        if (map->spans[merge_last].start < merged_start) {
            merged_start = map->spans[merge_last].start;
        }
        if (map->spans[merge_last].end > merged_end) {
            merged_end = map->spans[merge_last].end;
        }
        merge_last++;
    }

    size_t removed = merge_last - merge_first;
    if (removed == 0) {
        if (map->count >= PILOT_VERIFIED_MAX_SPANS) {
            return false;
        }
        for (size_t k = map->count; k > merge_first; k--) {
            map->spans[k] = map->spans[k - 1];
        }
        map->spans[merge_first].start = merged_start;
        map->spans[merge_first].end = merged_end;
        map->count += 1;
        return true;
    }

    map->spans[merge_first].start = merged_start;
    map->spans[merge_first].end = merged_end;
    size_t shift = removed - 1;
    if (shift > 0) {
        for (size_t k = merge_first + 1; k + shift < map->count; k++) {
            map->spans[k] = map->spans[k + shift];
        }
        map->count -= shift;
    }
    return true;
}

bool pilot_verified_contains(
    const PilotVerifiedMap * PILOT_SINGLE map,
    int64_t point
) {
    if (!map || point < 0) {
        return false;
    }
    for (size_t i = 0; i < map->count; i++) {
        if (point < map->spans[i].start) {
            return false;
        }
        if (point >= map->spans[i].start && point < map->spans[i].end) {
            return true;
        }
    }
    return false;
}

int64_t pilot_verified_contiguous_end(
    const PilotVerifiedMap * PILOT_SINGLE map,
    int64_t from_point
) {
    if (!map || from_point < 0) {
        return from_point;
    }
    for (size_t i = 0; i < map->count; i++) {
        if (from_point < map->spans[i].start) {
            return from_point;
        }
        if (from_point >= map->spans[i].start && from_point < map->spans[i].end) {
            return map->spans[i].end;
        }
    }
    return from_point;
}

bool pilot_verified_nearest_before(
    const PilotVerifiedMap * PILOT_SINGLE map,
    int64_t target,
    int64_t * PILOT_SINGLE out_point
) {
    if (!map || !out_point || target < 0 || map->count == 0) {
        return false;
    }
    bool found = false;
    int64_t best = 0;
    for (size_t i = 0; i < map->count; i++) {
        if (map->spans[i].start > target) {
            break;
        }
        if (target < map->spans[i].end) {
            *out_point = target;
            return true;
        }
        if (map->spans[i].end > map->spans[i].start) {
            best = map->spans[i].end - 1;
            found = true;
        }
    }
    if (found) {
        *out_point = best;
    }
    return found;
}

int64_t pilot_verified_total_covered(const PilotVerifiedMap * PILOT_SINGLE map) {
    if (!map) {
        return 0;
    }
    int64_t sum = 0;
    for (size_t i = 0; i < map->count; i++) {
        if (map->spans[i].end > map->spans[i].start) {
            sum += (map->spans[i].end - map->spans[i].start);
        }
    }
    return sum;
}
