#ifndef PILOT_AVIO_RING_H
#define PILOT_AVIO_RING_H

#include "pilot_bounds.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum PilotIOStatus : int32_t {
    PILOT_IO_OK = 0,
    PILOT_IO_EOF = -1,
    PILOT_IO_CANCELLED = -2,
    PILOT_IO_ERROR = -3,
    PILOT_IO_INVALID = -4,
} PilotIOStatus;

typedef struct PilotByteSource PilotByteSource;

typedef struct PilotIODemand {
    int64_t offset;
    size_t desired_bytes;
    uint64_t generation;
    bool has_demand;
    bool closed;
} PilotIODemand;

typedef struct PilotIOStats {
    uint64_t bytes_pushed;
    uint64_t bytes_served;
    uint64_t cache_hits;
    uint64_t cache_misses;
    uint64_t seek_count;
    uint64_t hole_waits;
    uint64_t cancel_count;
    int64_t window_start;
    int64_t window_end;
    int64_t cursor;
    int64_t total_size;
} PilotIOStats;

/// Allocates a bounded, thread-safe seekable byte source for custom AVIOContext feeding.
PilotByteSource * PILOT_SINGLE pilot_byte_source_create(size_t window_capacity, int64_t total_size);

/// Destroys the byte source after signaling closure to any waiters.
void pilot_byte_source_destroy(PilotByteSource * PILOT_SINGLE source);

/// Updates known total byte length (e.g. from Content-Range or growing stream).
void pilot_byte_source_set_total_size(PilotByteSource * PILOT_SINGLE source, int64_t total_size);

/// Consumer read (used by AVIOContext read_packet). Blocks only until bytes arrive, EOF, error, or cancel.
/// Returns >0 bytes read, 0 on clean EOF, or negative PilotIOStatus.
int32_t pilot_byte_source_read(
    PilotByteSource * PILOT_SINGLE source,
    uint8_t * PILOT_COUNTED_BY(max_bytes) dst,
    size_t max_bytes
);

/// Consumer seek (used by AVIOContext seek callback). Supports SEEK_SET, SEEK_CUR, SEEK_END, and query_size=true.
int64_t pilot_byte_source_seek(
    PilotByteSource * PILOT_SINGLE source,
    int64_t offset,
    int32_t whence,
    bool query_size
);

/// Producer blocks until consumer demands bytes or prefetch headroom opens (or timeout_ms elapses).
PilotIODemand pilot_byte_source_wait_demand(
    PilotByteSource * PILOT_SINGLE source,
    int32_t timeout_ms
);

/// Producer pushes verified contiguous bytes starting at file `offset` for `generation`.
/// Stale generations are safely ignored without corrupting the active window.
bool pilot_byte_source_push(
    PilotByteSource * PILOT_SINGLE source,
    int64_t offset,
    uint64_t generation,
    const uint8_t * PILOT_COUNTED_BY(length) data,
    size_t length
);

/// Producer records a temporary verified-range hole / 503 retry wait (NEVER treated as EOF).
void pilot_byte_source_note_hole_wait(PilotByteSource * PILOT_SINGLE source);

/// Producer signals genuine EOF at exact final_size for `generation`.
void pilot_byte_source_signal_eof(
    PilotByteSource * PILOT_SINGLE source,
    int64_t final_size,
    uint64_t generation
);

/// Producer signals fatal unrecoverable I/O error for `generation`.
void pilot_byte_source_signal_error(
    PilotByteSource * PILOT_SINGLE source,
    int32_t error_code,
    uint64_t generation
);

/// Immediately cancels any parked read or demand wait and increments generation.
uint64_t pilot_byte_source_cancel(PilotByteSource * PILOT_SINGLE source);

/// Clears cancellation flag for subsequent reads/seeks after a seek barrier completes.
void pilot_byte_source_resume(PilotByteSource * PILOT_SINGLE source);

/// Permanently closes the byte source, waking all waiters.
void pilot_byte_source_close(PilotByteSource * PILOT_SINGLE source);

/// Snapshot of I/O statistics and current cache window.
PilotIOStats pilot_byte_source_stats(PilotByteSource * PILOT_SINGLE source);

#ifdef __cplusplus
}
#endif

#endif /* PILOT_AVIO_RING_H */
