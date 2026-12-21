#ifndef PILOT_SESSION_H
#define PILOT_SESSION_H

#include "pilot_avio_ring.h"
#include "pilot_bounds.h"
#include "pilot_clock.h"
#include "pilot_tracks.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PilotSession PilotSession;

typedef enum PilotVideoDecodeMode : int32_t {
    PILOT_VIDEO_MODE_AUTO = 0,           ///< HW passthrough for AVCC/HVCC H.264/HEVC; SW NV12 for MPEG-4 Part 2 / others.
    PILOT_VIDEO_MODE_FORCE_SOFTWARE = 1, ///< Always decode to NV12 via libavcodec + libswscale.
} PilotVideoDecodeMode;

typedef enum PilotVideoOutputKind : int32_t {
    PILOT_VIDEO_OUT_NONE = 0,
    PILOT_VIDEO_OUT_COMPRESSED_H264 = 1,
    PILOT_VIDEO_OUT_COMPRESSED_HEVC = 2,
    PILOT_VIDEO_OUT_SW_NV12 = 3,
} PilotVideoOutputKind;

typedef enum PilotUnitKind : int32_t {
    PILOT_UNIT_AGAIN = 0,
    PILOT_UNIT_VIDEO_COMPRESSED = 1,
    PILOT_UNIT_VIDEO_NV12 = 2,
    PILOT_UNIT_AUDIO_PCM = 3,
    PILOT_UNIT_SUBTITLE_CUE = 4,
    PILOT_UNIT_EOF = 5,
    PILOT_UNIT_CANCELLED = 6,
    PILOT_UNIT_ERROR = -1,
} PilotUnitKind;

typedef enum PilotSeekStrategy : int32_t {
    PILOT_SEEK_INDEX_DIRECT = 0,
    PILOT_SEEK_CLUSTER_SCAN_INDEXED = 1,
    PILOT_SEEK_BYTE_BISECTION = 2,
    PILOT_SEEK_FAILED = -1,
} PilotSeekStrategy;

typedef struct PilotStreamSummary {
    int32_t stream_index;
    int32_t kind_ordinal;
    PilotTrackKind kind;
    bool is_default;
    bool is_forced;
    bool is_commentary;
    bool is_sdh;
    int32_t width;
    int32_t height;
    int32_t sample_rate;
    int32_t channels;
    int32_t timebase_num;
    int32_t timebase_den;
    char codec_name[16];
    char language[16];
    char title[64];
} PilotStreamSummary;

typedef struct PilotMediaSummary {
    int64_t duration_us;           ///< -1 if unknown / absent in container header.
    bool has_container_duration;
    bool has_video_index_entries;
    int32_t video_index_entry_count;
    int32_t active_video_stream;
    int32_t active_audio_stream;
    int32_t stream_count;
    int32_t font_attachment_count;
    PilotVideoOutputKind video_output_kind;
    int32_t video_width;
    int32_t video_height;
    int32_t audio_sample_rate;
    int32_t audio_channels;
    bool audio_drc_disabled;
    char format_name[32];
} PilotMediaSummary;

typedef struct PilotUnitView {
    PilotUnitKind kind;
    uint64_t generation;
    uint64_t audio_generation;
    int32_t stream_index;
    PilotTime pts;
    PilotTime dts;
    PilotTime duration;
    int64_t pts_us;
    bool is_keyframe;
    bool do_not_display;
    bool audio_was_discontinuity;

    // Video NV12 fields (valid when kind == PILOT_UNIT_VIDEO_NV12)
    int32_t width;
    int32_t height;
    int32_t y_stride;
    int32_t uv_stride;

    // Audio PCM fields (valid when kind == PILOT_UNIT_AUDIO_PCM, interleaved Float32)
    int32_t sample_rate;
    int32_t channels;
    int32_t frame_count;

    // Generic byte length of payload accessible via pilot_session_copy_* helpers
    size_t payload_size;
    int32_t error_code;
} PilotUnitView;

typedef struct PilotSeekReport {
    PilotSeekStrategy strategy;
    int64_t target_us;
    int64_t landed_keyframe_us;
    uint64_t generation;
    uint64_t audio_generation;
    int32_t probe_packets;
    int32_t error_code;
} PilotSeekReport;

/// Opens a C23 FFmpeg session over a custom PilotByteSource (no FFmpeg network stack).
/// `preferred_audio_stream` may be -1 to select default audio.
PilotSession * PILOT_SINGLE pilot_session_open(
    PilotByteSource * PILOT_SINGLE byte_source,
    PilotVideoDecodeMode video_mode,
    int32_t preferred_audio_stream,
    int32_t * PILOT_SINGLE out_error
);

/// Closes and frees all FFmpeg/codec/resampler resources (does NOT destroy byte_source).
void pilot_session_close(PilotSession * PILOT_SINGLE session);

/// Returns media/container summary including whether Duration and Cues/Index were present.
PilotMediaSummary pilot_session_summary(const PilotSession * PILOT_SINGLE session);

/// Copies discovered stream metadata into caller-owned buffer; returns count written.
size_t pilot_session_streams(
    const PilotSession * PILOT_SINGLE session,
    PilotStreamSummary * PILOT_COUNTED_BY(capacity) out_streams,
    size_t capacity
);

/// Returns length of active video codec extradata (avcC/hvcC) for hardware VideoToolbox setup.
size_t pilot_session_video_extradata_size(const PilotSession * PILOT_SINGLE session);

/// Copies active video codec extradata into caller-provided buffer.
size_t pilot_session_copy_video_extradata(
    const PilotSession * PILOT_SINGLE session,
    uint8_t * PILOT_COUNTED_BY(capacity) out_buf,
    size_t capacity
);

/// Advances demux/decode by one emitted unit (compressed video, NV12 frame, Float32 PCM, or in-band subtitle cue).
/// Returned payload remains valid until the next pilot_session_* mutating call.
PilotUnitView pilot_session_step(PilotSession * PILOT_SINGLE session);

/// Copies current compressed video, audio PCM, or subtitle UTF-8 payload into a Swift-owned buffer.
size_t pilot_session_copy_payload(
    const PilotSession * PILOT_SINGLE session,
    uint8_t * PILOT_COUNTED_BY(capacity) out_buf,
    size_t capacity
);

/// Copies current NV12 Y and UV planes into caller-owned CVPixelBuffer planes (respecting destination strides).
bool pilot_session_copy_nv12(
    const PilotSession * PILOT_SINGLE session,
    uint8_t * PILOT_COUNTED_BY(dst_y_size) dst_y,
    size_t dst_y_size,
    int32_t dst_y_stride,
    uint8_t * PILOT_COUNTED_BY(dst_uv_size) dst_uv,
    size_t dst_uv_size,
    int32_t dst_uv_stride
);

/// Switches active embedded audio stream mid-playback (reopens decoder with drc_scale=0 + resets AudioClockAnchor).
bool pilot_session_select_audio(
    PilotSession * PILOT_SINGLE session,
    int32_t stream_index,
    PilotMediaSummary * PILOT_SINGLE out_updated_summary,
    uint64_t * PILOT_SINGLE out_audio_generation
);

/// Seeks cleanly across indexed, unindexed, and unknown-duration containers with generation tagging and exact preroll.
PilotSeekReport pilot_session_seek(
    PilotSession * PILOT_SINGLE session,
    int64_t target_us
);

/// Returns current AudioClockAnchor telemetry snapshot.
PilotAudioClockAnchor pilot_session_audio_clock(const PilotSession * PILOT_SINGLE session);

/// Returns total decoded/emitted counters for diagnostics.
void pilot_session_counters(
    const PilotSession * PILOT_SINGLE session,
    uint64_t * PILOT_SINGLE out_video_units,
    uint64_t * PILOT_SINGLE out_audio_units,
    uint64_t * PILOT_SINGLE out_subtitle_cues,
    uint64_t * PILOT_SINGLE out_preroll_dropped
);

#ifdef __cplusplus
}
#endif

#endif /* PILOT_SESSION_H */
