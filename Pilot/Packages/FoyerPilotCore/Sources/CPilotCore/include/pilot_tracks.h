#ifndef PILOT_TRACKS_H
#define PILOT_TRACKS_H

#include "pilot_bounds.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum PilotTrackKind : int32_t {
    PILOT_TRACK_VIDEO = 0,
    PILOT_TRACK_AUDIO = 1,
    PILOT_TRACK_SUBTITLE = 2,
} PilotTrackKind;

typedef struct PilotServerTrack {
    int32_t server_index;
    int32_t embedded_ordinal; ///< Caller-supplied ordinal among embedded tracks of same kind, or -1 to auto-derive.
    PilotTrackKind kind;
    bool is_external;
    bool is_default;
    bool is_forced;
    bool is_commentary;
    bool is_sdh;
    int32_t channels;
    char codec[16];
    char language[16];
    char title[64];
} PilotServerTrack;

typedef struct PilotContainerTrack {
    int32_t container_stream_index;
    int32_t kind_ordinal;
    PilotTrackKind kind;
    bool is_default;
    bool is_forced;
    bool is_commentary;
    bool is_sdh;
    int32_t channels;
    char codec[16];
    char language[16];
    char title[64];
} PilotContainerTrack;

typedef struct PilotTrackMatchResult {
    int32_t server_index;
    int32_t container_stream_index; ///< -1 if unmatched or external sidecar.
    int32_t confidence_score;
    bool matched;
    bool ambiguous;
    bool is_external;
} PilotTrackMatchResult;

/// Canonicalizes ISO-639-1/2B/2T language tags to 3-letter lowercase codes into out_buf (size >= 8).
void pilot_canonicalize_language(
    const char * PILOT_COUNTED_BY(in_len) input,
    size_t in_len,
    char * PILOT_COUNTED_BY(out_cap) out_buf,
    size_t out_cap
);

/// Canonicalizes codec aliases (e.g. a52->ac3, mp4a->aac, xvid->mpeg4, srt->subrip) into out_buf.
void pilot_canonicalize_codec(
    const char * PILOT_COUNTED_BY(in_len) input,
    size_t in_len,
    char * PILOT_COUNTED_BY(out_cap) out_buf,
    size_t out_cap
);

/// Multi-evidence 1:1 semantic track matcher.
/// External tracks are strictly isolated and never shift embedded per-kind ordinals.
size_t pilot_match_tracks(
    const PilotServerTrack * PILOT_COUNTED_BY(server_count) server_tracks,
    size_t server_count,
    const PilotContainerTrack * PILOT_COUNTED_BY(container_count) container_tracks,
    size_t container_count,
    PilotTrackMatchResult * PILOT_COUNTED_BY(result_capacity) out_results,
    size_t result_capacity
);

#ifdef __cplusplus
}
#endif

#endif /* PILOT_TRACKS_H */
