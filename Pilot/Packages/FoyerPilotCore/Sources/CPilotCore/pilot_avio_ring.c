#include "pilot_avio_ring.h"

#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>

struct PilotByteSource {
    pthread_mutex_t mu;
    pthread_cond_t cond_data;
    pthread_cond_t cond_demand;

    uint8_t * PILOT_COUNTED_BY(capacity) storage;
    size_t capacity;

    int64_t window_start;
    int64_t window_end;
    int64_t cursor;
    int64_t total_size;

    uint64_t generation;
    bool eof_reached;
    bool cancelled;
    bool closed;
    int32_t error_code;

    // Active consumer demand or prefetch target
    bool demand_active;
    int64_t demand_offset;
    size_t demand_bytes;

    // Telemetry
    uint64_t bytes_pushed;
    uint64_t bytes_served;
    uint64_t cache_hits;
    uint64_t cache_misses;
    uint64_t seek_count;
    uint64_t hole_waits;
    uint64_t cancel_count;
};

static size_t clamp_chunk_size(size_t capacity) {
    size_t target = capacity / 4;
    if (target < 65536) {
        target = 65536;
    }
    if (target > 524288) {
        target = 524288;
    }
    if (target > capacity) {
        target = capacity;
    }
    return target;
}

PilotByteSource * PILOT_SINGLE pilot_byte_source_create(size_t window_capacity, int64_t total_size) {
    if (window_capacity < 65536) {
        window_capacity = 65536;
    }
    if (window_capacity > 16U * 1024U * 1024U) {
        window_capacity = 16U * 1024U * 1024U;
    }

    PilotByteSource * PILOT_SINGLE src = calloc(1, sizeof(PilotByteSource));
    if (!src) {
        return NULL;
    }

    uint8_t * PILOT_BIDI_INDEXABLE mem = malloc(window_capacity);
    if (!mem) {
        free(src);
        return NULL;
    }

    src->storage = mem;
    src->capacity = window_capacity;
    src->window_start = 0;
    src->window_end = 0;
    src->cursor = 0;
    src->total_size = (total_size >= 0) ? total_size : -1;
    src->generation = 1;

    pthread_mutex_init(&src->mu, NULL);
    pthread_cond_init(&src->cond_data, NULL);
    pthread_cond_init(&src->cond_demand, NULL);
    return src;
}

void pilot_byte_source_destroy(PilotByteSource * PILOT_SINGLE source) {
    if (!source) {
        return;
    }
    pilot_byte_source_close(source);
    pthread_cond_destroy(&source->cond_data);
    pthread_cond_destroy(&source->cond_demand);
    pthread_mutex_destroy(&source->mu);
    free(source->storage);
    source->storage = NULL;
    source->capacity = 0;
    free(source);
}

void pilot_byte_source_set_total_size(PilotByteSource * PILOT_SINGLE source, int64_t total_size) {
    if (!source || total_size < 0) {
        return;
    }
    pthread_mutex_lock(&source->mu);
    source->total_size = total_size;
    pthread_mutex_unlock(&source->mu);
}

static void request_prefetch_locked(PilotByteSource * PILOT_SINGLE src) {
    if (src->closed || src->cancelled) {
        return;
    }
    int64_t ahead = (src->cursor >= src->window_start && src->cursor <= src->window_end)
        ? (src->window_end - src->cursor)
        : 0;
    size_t low_water = src->capacity / 2;
    if (ahead >= (int64_t)low_water) {
        return;
    }
    int64_t next_offset = (src->cursor >= src->window_start && src->cursor <= src->window_end)
        ? src->window_end
        : src->cursor;
    if (src->total_size >= 0 && next_offset >= src->total_size) {
        return;
    }
    src->demand_active = true;
    src->demand_offset = next_offset;
    src->demand_bytes = clamp_chunk_size(src->capacity);
    pthread_cond_broadcast(&src->cond_demand);
}

int32_t pilot_byte_source_read(
    PilotByteSource * PILOT_SINGLE source,
    uint8_t * PILOT_COUNTED_BY(max_bytes) dst,
    size_t max_bytes
) {
    if (!source || !dst || max_bytes == 0) {
        return PILOT_IO_INVALID;
    }

    pthread_mutex_lock(&source->mu);
    for (;;) {
        if (source->closed || source->cancelled) {
            pthread_mutex_unlock(&source->mu);
            return PILOT_IO_CANCELLED;
        }
        if (source->error_code != 0) {
            int32_t err = source->error_code;
            pthread_mutex_unlock(&source->mu);
            return (err < 0) ? err : PILOT_IO_ERROR;
        }

        // Serve from sliding window if cursor is covered.
        if (source->cursor >= source->window_start && source->cursor < source->window_end) {
            size_t rel = (size_t)(source->cursor - source->window_start);
            size_t avail = (size_t)(source->window_end - source->cursor);
            size_t to_copy = (avail < max_bytes) ? avail : max_bytes;

            // Bounds-checked copy into caller buffer.
            size_t cap = source->capacity;
            if (rel + to_copy <= cap) {
                for (size_t i = 0; i < to_copy; i++) {
                    dst[i] = source->storage[rel + i];
                }
            } else {
                pthread_mutex_unlock(&source->mu);
                return PILOT_IO_ERROR;
            }

            source->cursor += (int64_t)to_copy;
            source->bytes_served += to_copy;
            source->cache_hits += 1;
            request_prefetch_locked(source);
            pthread_mutex_unlock(&source->mu);
            return (int32_t)to_copy;
        }

        // Check genuine EOF.
        if (source->total_size >= 0 && source->cursor >= source->total_size) {
            pthread_mutex_unlock(&source->mu);
            return 0;
        }
        if (source->eof_reached && source->cursor >= source->window_end) {
            pthread_mutex_unlock(&source->mu);
            return 0;
        }

        // Demand bytes at exact cursor offset and wait for producer.
        source->cache_misses += 1;
        source->demand_active = true;
        source->demand_offset = source->cursor;
        size_t want = clamp_chunk_size(source->capacity);
        if (max_bytes > want && max_bytes <= source->capacity) {
            want = max_bytes;
        }
        source->demand_bytes = want;
        pthread_cond_broadcast(&source->cond_demand);
        pthread_cond_wait(&source->cond_data, &source->mu);
    }
}

int64_t pilot_byte_source_seek(
    PilotByteSource * PILOT_SINGLE source,
    int64_t offset,
    int32_t whence,
    bool query_size
) {
    if (!source) {
        return PILOT_IO_INVALID;
    }

    pthread_mutex_lock(&source->mu);
    if (query_size) {
        int64_t sz = source->total_size;
        pthread_mutex_unlock(&source->mu);
        return sz;
    }

    int64_t target = 0;
    if (whence == SEEK_SET) {
        target = offset;
    } else if (whence == SEEK_CUR) {
        target = source->cursor + offset;
    } else if (whence == SEEK_END) {
        if (source->total_size < 0) {
            pthread_mutex_unlock(&source->mu);
            return PILOT_IO_ERROR;
        }
        target = source->total_size + offset;
    } else {
        pthread_mutex_unlock(&source->mu);
        return PILOT_IO_INVALID;
    }

    if (target < 0) {
        pthread_mutex_unlock(&source->mu);
        return PILOT_IO_INVALID;
    }
    if (source->total_size >= 0 && target > source->total_size) {
        target = source->total_size;
    }

    source->cursor = target;
    source->seek_count += 1;
    source->eof_reached = false;

    // If seeking outside the currently cached window, advance generation and issue immediate demand.
    if (target < source->window_start || target >= source->window_end) {
        source->generation += 1;
        source->demand_active = true;
        source->demand_offset = target;
        source->demand_bytes = clamp_chunk_size(source->capacity);
        pthread_cond_broadcast(&source->cond_demand);
    }

    pthread_mutex_unlock(&source->mu);
    return target;
}

PilotIODemand pilot_byte_source_wait_demand(
    PilotByteSource * PILOT_SINGLE source,
    int32_t timeout_ms
) {
    PilotIODemand out = {0};
    if (!source) {
        out.closed = true;
        return out;
    }

    pthread_mutex_lock(&source->mu);
    if (!source->demand_active && !source->closed) {
        struct timeval tv;
        gettimeofday(&tv, NULL);
        struct timespec ts;
        int64_t total_ns = (int64_t)tv.tv_usec * 1000LL + (int64_t)timeout_ms * 1000000LL;
        ts.tv_sec = tv.tv_sec + (time_t)(total_ns / 1000000000LL);
        ts.tv_nsec = (long)(total_ns % 1000000000LL);
        pthread_cond_timedwait(&source->cond_demand, &source->mu, &ts);
    }

    out.closed = source->closed;
    if (source->demand_active && !source->closed && !source->cancelled) {
        out.has_demand = true;
        out.offset = source->demand_offset;
        out.desired_bytes = source->demand_bytes;
        out.generation = source->generation;
        source->demand_active = false;
    }
    pthread_mutex_unlock(&source->mu);
    return out;
}

bool pilot_byte_source_push(
    PilotByteSource * PILOT_SINGLE source,
    int64_t offset,
    uint64_t generation,
    const uint8_t * PILOT_COUNTED_BY(length) data,
    size_t length
) {
    if (!source || !data || length == 0 || offset < 0) {
        return false;
    }

    pthread_mutex_lock(&source->mu);
    if (source->closed || generation != source->generation) {
        pthread_mutex_unlock(&source->mu);
        return false;
    }

    size_t cap = source->capacity;
    size_t accept_len = (length <= cap) ? length : cap;

    // Case 1: Append contiguously to current window if it fits (or after compacting already-read prefix).
    if (source->window_end > source->window_start && offset == source->window_end) {
        size_t cur_used = (size_t)(source->window_end - source->window_start);
        if (cur_used + accept_len > cap) {
            // Compact consumed prefix before cursor, retaining up to 64 KiB behind cursor for small backward seeks.
            int64_t keep_from = source->cursor - 65536;
            if (keep_from < source->window_start) {
                keep_from = source->window_start;
            }
            if (keep_from > source->window_end) {
                keep_from = source->window_end;
            }
            size_t drop = (size_t)(keep_from - source->window_start);
            if (drop > 0 && drop <= cur_used) {
                size_t rem = cur_used - drop;
                for (size_t i = 0; i < rem; i++) {
                    source->storage[i] = source->storage[drop + i];
                }
                source->window_start += (int64_t)drop;
                cur_used = rem;
            }
            // If still doesn't fit, only trim bytes strictly behind cursor; otherwise leave unread window intact.
            if (cur_used + accept_len > cap) {
                int64_t unread_start = (source->cursor > source->window_start) ? source->cursor : source->window_start;
                size_t max_safe_drop = (unread_start > source->window_start)
                    ? (size_t)(unread_start - source->window_start)
                    : 0;
                size_t need_drop = (cur_used + accept_len) - cap;
                if (need_drop <= max_safe_drop && need_drop < cur_used) {
                    size_t rem = cur_used - need_drop;
                    for (size_t i = 0; i < rem; i++) {
                        source->storage[i] = source->storage[need_drop + i];
                    }
                    source->window_start += (int64_t)need_drop;
                    cur_used = rem;
                } else {
                    // Window already full ahead of cursor; don't overwrite unread bytes!
                    pthread_cond_broadcast(&source->cond_data);
                    pthread_mutex_unlock(&source->mu);
                    return true;
                }
            }
        }

        for (size_t i = 0; i < accept_len; i++) {
            source->storage[cur_used + i] = data[i];
        }
        source->window_end = source->window_start + (int64_t)(cur_used + accept_len);
    } else {
        // Case 2: Fresh window anchored at `offset` (post-seek or initial fill).
        for (size_t i = 0; i < accept_len; i++) {
            source->storage[i] = data[i];
        }
        source->window_start = offset;
        source->window_end = offset + (int64_t)accept_len;
    }

    source->bytes_pushed += accept_len;
    pthread_cond_broadcast(&source->cond_data);
    pthread_mutex_unlock(&source->mu);
    return true;
}

void pilot_byte_source_note_hole_wait(PilotByteSource * PILOT_SINGLE source) {
    if (!source) {
        return;
    }
    pthread_mutex_lock(&source->mu);
    source->hole_waits += 1;
    pthread_mutex_unlock(&source->mu);
}

void pilot_byte_source_signal_eof(
    PilotByteSource * PILOT_SINGLE source,
    int64_t final_size,
    uint64_t generation
) {
    if (!source) {
        return;
    }
    pthread_mutex_lock(&source->mu);
    if (generation == source->generation) {
        if (final_size >= 0) {
            source->total_size = final_size;
        }
        source->eof_reached = true;
        pthread_cond_broadcast(&source->cond_data);
    }
    pthread_mutex_unlock(&source->mu);
}

void pilot_byte_source_signal_error(
    PilotByteSource * PILOT_SINGLE source,
    int32_t error_code,
    uint64_t generation
) {
    if (!source) {
        return;
    }
    pthread_mutex_lock(&source->mu);
    if (generation == source->generation) {
        source->error_code = (error_code != 0) ? error_code : PILOT_IO_ERROR;
        pthread_cond_broadcast(&source->cond_data);
    }
    pthread_mutex_unlock(&source->mu);
}

uint64_t pilot_byte_source_cancel(PilotByteSource * PILOT_SINGLE source) {
    if (!source) {
        return 0;
    }
    pthread_mutex_lock(&source->mu);
    source->cancelled = true;
    source->generation += 1;
    source->cancel_count += 1;
    source->demand_active = false;
    uint64_t gen = source->generation;
    pthread_cond_broadcast(&source->cond_data);
    pthread_cond_broadcast(&source->cond_demand);
    pthread_mutex_unlock(&source->mu);
    return gen;
}

void pilot_byte_source_resume(PilotByteSource * PILOT_SINGLE source) {
    if (!source) {
        return;
    }
    pthread_mutex_lock(&source->mu);
    source->cancelled = false;
    source->error_code = 0;
    source->eof_reached = false;
    pthread_mutex_unlock(&source->mu);
}

void pilot_byte_source_close(PilotByteSource * PILOT_SINGLE source) {
    if (!source) {
        return;
    }
    pthread_mutex_lock(&source->mu);
    source->closed = true;
    source->cancelled = true;
    source->generation += 1;
    pthread_cond_broadcast(&source->cond_data);
    pthread_cond_broadcast(&source->cond_demand);
    pthread_mutex_unlock(&source->mu);
}

PilotIOStats pilot_byte_source_stats(PilotByteSource * PILOT_SINGLE source) {
    PilotIOStats st = {0};
    if (!source) {
        return st;
    }
    pthread_mutex_lock(&source->mu);
    st.bytes_pushed = source->bytes_pushed;
    st.bytes_served = source->bytes_served;
    st.cache_hits = source->cache_hits;
    st.cache_misses = source->cache_misses;
    st.seek_count = source->seek_count;
    st.hole_waits = source->hole_waits;
    st.cancel_count = source->cancel_count;
    st.window_start = source->window_start;
    st.window_end = source->window_end;
    st.cursor = source->cursor;
    st.total_size = source->total_size;
    pthread_mutex_unlock(&source->mu);
    return st;
}
