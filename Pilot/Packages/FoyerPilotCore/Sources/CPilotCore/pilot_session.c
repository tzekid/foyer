#include "pilot_session.h"

#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>

PILOT_ASSUME_UNSAFE_BEGIN
#include <AetherLibavcodec/avcodec.h>
#include <AetherLibavformat/avformat.h>
#include <AetherLibavutil/avutil.h>
#include <AetherLibavutil/channel_layout.h>
#include <AetherLibavutil/dict.h>
#include <AetherLibavutil/imgutils.h>
#include <AetherLibavutil/opt.h>
#include <AetherLibswresample/swresample.h>
#include <AetherLibswscale/swscale.h>
PILOT_ASSUME_SINGLE_END

#define PILOT_AVIO_BUF_SIZE 65536
#define PILOT_INITIAL_PAYLOAD_CAP (512U * 1024U)
#define PILOT_MAX_STREAMS 64
#define PILOT_PREROLL_TOLERANCE_US 20000LL

struct PilotSession {
    PilotByteSource * PILOT_SINGLE byte_source;
    AVIOContext * PILOT_SINGLE avio_ctx;
    AVFormatContext * PILOT_SINGLE fmt_ctx;

    PilotVideoDecodeMode requested_video_mode;
    PilotVideoOutputKind video_output_kind;

    int32_t active_video_stream;
    int32_t active_audio_stream;
    int32_t font_attachment_count;

    AVCodecContext * PILOT_SINGLE video_dec;
    AVCodecContext * PILOT_SINGLE audio_dec;
    struct SwsContext * PILOT_SINGLE sws_ctx;
    struct SwrContext * PILOT_SINGLE swr_ctx;

    AVPacket * PILOT_SINGLE pkt;
    AVPacket * PILOT_SINGLE stashed_pkt;
    bool has_stashed_pkt;

    AVFrame * PILOT_SINGLE video_frame;
    AVFrame * PILOT_SINGLE audio_frame;

    // Reusable bounds-checked payload buffer (compressed video, Float32 PCM, or UTF-8 subtitle cue)
    uint8_t * PILOT_COUNTED_BY(payload_cap) payload_buf;
    size_t payload_cap;
    size_t payload_len;

    // Reusable bounds-checked NV12 frame buffers for software video decode
    uint8_t * PILOT_COUNTED_BY(nv12_y_cap) nv12_y;
    size_t nv12_y_cap;
    int32_t nv12_y_stride;

    uint8_t * PILOT_COUNTED_BY(nv12_uv_cap) nv12_uv;
    size_t nv12_uv_cap;
    int32_t nv12_uv_stride;

    int32_t nv12_width;
    int32_t nv12_height;

    int32_t audio_out_sample_rate;
    int32_t audio_out_channels;
    bool audio_drc_disabled;

    PilotAudioClockAnchor audio_clock;

    uint64_t generation;
    uint64_t audio_generation;

    // Seek & preroll state
    bool preroll_video_active;
    bool preroll_audio_active;
    bool waiting_video_keyframe;
    int64_t preroll_target_us;

    bool demux_eof;
    bool video_drain_sent;
    bool audio_drain_sent;
    int64_t last_video_pts_us;

    // Diagnostics counters
    uint64_t video_units_emitted;
    uint64_t audio_units_emitted;
    uint64_t subtitle_cues_emitted;
    uint64_t preroll_dropped;
};

static void copy_cstr_bounded(
    const char * PILOT_UNSAFE_INDEXABLE src,
    char * PILOT_COUNTED_BY(dst_cap) dst,
    size_t dst_cap
) {
    if (!dst || dst_cap == 0) {
        return;
    }
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t i = 0;
    while (i + 1 < dst_cap && src[i] != '\0') {
        dst[i] = src[i];
        i++;
    }
    dst[i] = '\0';
}

static bool ensure_payload_capacity(PilotSession * PILOT_SINGLE s, size_t needed) {
    if (needed <= s->payload_cap && s->payload_buf != NULL) {
        return true;
    }
    size_t new_cap = (s->payload_cap > 0) ? s->payload_cap : PILOT_INITIAL_PAYLOAD_CAP;
    while (new_cap < needed) {
        if (new_cap > (size_t)(64U * 1024U * 1024U)) {
            return false;
        }
        new_cap *= 2;
    }
    uint8_t * PILOT_BIDI_INDEXABLE next = malloc(new_cap);
    if (!next) {
        return false;
    }
    free(s->payload_buf);
    s->payload_buf = next;
    s->payload_cap = new_cap;
    return true;
}

static bool ensure_nv12_buffers(PilotSession * PILOT_SINGLE s, int32_t width, int32_t height) {
    if (width <= 0 || height <= 0 || width > 8192 || height > 4320) {
        return false;
    }
    int32_t y_stride = (width + 63) & ~63;
    int32_t uv_stride = y_stride;
    int32_t uv_height = (height + 1) / 2;

    size_t y_need = (size_t)y_stride * (size_t)height;
    size_t uv_need = (size_t)uv_stride * (size_t)uv_height;

    if (y_need > s->nv12_y_cap || !s->nv12_y) {
        uint8_t * PILOT_BIDI_INDEXABLE ny = malloc(y_need);
        if (!ny) {
            return false;
        }
        free(s->nv12_y);
        s->nv12_y = ny;
        s->nv12_y_cap = y_need;
    }
    if (uv_need > s->nv12_uv_cap || !s->nv12_uv) {
        uint8_t * PILOT_BIDI_INDEXABLE nuv = malloc(uv_need);
        if (!nuv) {
            return false;
        }
        free(s->nv12_uv);
        s->nv12_uv = nuv;
        s->nv12_uv_cap = uv_need;
    }

    s->nv12_width = width;
    s->nv12_height = height;
    s->nv12_y_stride = y_stride;
    s->nv12_uv_stride = uv_stride;
    return true;
}

static int pilot_avio_read_cb(
    void * PILOT_UNSAFE_INDEXABLE opaque,
    uint8_t * PILOT_UNSAFE_INDEXABLE buf,
    int buf_size
) {
    if (!opaque || !buf || buf_size <= 0) {
        return AVERROR(EINVAL);
    }
    PilotByteSource * PILOT_SINGLE src = PILOT_FORGE_SINGLE(PilotByteSource *, opaque);
    size_t sz = (size_t)buf_size;
    uint8_t * PILOT_BIDI_INDEXABLE bounded = PILOT_FORGE_BIDI(uint8_t *, buf, sz);

    int32_t n = pilot_byte_source_read(src, bounded, sz);
    if (n > 0) {
        return (int)n;
    }
    if (n == 0) {
        return AVERROR_EOF;
    }
    if (n == PILOT_IO_CANCELLED) {
        return AVERROR(ECANCELED);
    }
    return AVERROR(EIO);
}

static int64_t pilot_avio_seek_cb(void * PILOT_UNSAFE_INDEXABLE opaque, int64_t offset, int whence) {
    if (!opaque) {
        return AVERROR(EINVAL);
    }
    PilotByteSource * PILOT_SINGLE src = PILOT_FORGE_SINGLE(PilotByteSource *, opaque);
    bool query_size = (whence & AVSEEK_SIZE) != 0;
    int clean_whence = whence & ~AVSEEK_FORCE;
    int64_t pos = pilot_byte_source_seek(src, offset, clean_whence, query_size);
    if (pos < 0) {
        return AVERROR(EIO);
    }
    return pos;
}

static AVStream * PILOT_SINGLE get_stream(const AVFormatContext * PILOT_SINGLE fmt, int32_t index) {
    if (!fmt || index < 0 || (unsigned int)index >= fmt->nb_streams) {
        return NULL;
    }
    size_t count = (size_t)fmt->nb_streams;
    AVStream * PILOT_UNSAFE_INDEXABLE * PILOT_BIDI_INDEXABLE streams =
        PILOT_FORGE_BIDI(AVStream * PILOT_UNSAFE_INDEXABLE *, fmt->streams, count * sizeof(AVStream *));
    return PILOT_FORGE_SINGLE(AVStream *, streams[index]);
}

static bool has_valid_avcc_or_hvcc(const AVCodecParameters * PILOT_SINGLE par) {
    if (!par || !par->extradata || par->extradata_size < 7) {
        return false;
    }
    size_t sz = (size_t)par->extradata_size;
    const uint8_t * PILOT_BIDI_INDEXABLE extra = PILOT_FORGE_BIDI(const uint8_t *, par->extradata, sz);
    if (par->codec_id == AV_CODEC_ID_H264) {
        // AVCDecoderConfigurationRecord begins with configurationVersion == 1
        return extra[0] == 1;
    }
    if (par->codec_id == AV_CODEC_ID_HEVC) {
        // HEVCDecoderConfigurationRecord begins with configurationVersion == 1 and >= 23 bytes
        return sz >= 23 && extra[0] == 1;
    }
    return false;
}

static bool open_video_pipeline(PilotSession * PILOT_SINGLE s) {
    if (s->video_dec) {
        AVCodecContext * PILOT_UNSAFE_INDEXABLE raw_vc = s->video_dec;
        avcodec_free_context(&raw_vc);
        s->video_dec = NULL;
    }
    if (s->sws_ctx) {
        sws_freeContext(s->sws_ctx);
        s->sws_ctx = NULL;
    }
    s->video_output_kind = PILOT_VIDEO_OUT_NONE;

    AVStream * PILOT_SINGLE vst = get_stream(s->fmt_ctx, s->active_video_stream);
    if (!vst || !vst->codecpar) {
        return true; // Audio-only stream is permitted
    }
    AVCodecParameters * PILOT_SINGLE par = PILOT_FORGE_SINGLE(AVCodecParameters *, vst->codecpar);

    if (s->requested_video_mode == PILOT_VIDEO_MODE_AUTO && has_valid_avcc_or_hvcc(par)) {
        if (par->codec_id == AV_CODEC_ID_H264) {
            s->video_output_kind = PILOT_VIDEO_OUT_COMPRESSED_H264;
            return true;
        }
        if (par->codec_id == AV_CODEC_ID_HEVC) {
            s->video_output_kind = PILOT_VIDEO_OUT_COMPRESSED_HEVC;
            return true;
        }
    }

    const AVCodec * PILOT_SINGLE codec = PILOT_FORGE_SINGLE(const AVCodec *, avcodec_find_decoder(par->codec_id));
    if (!codec) {
        return false;
    }
    AVCodecContext * PILOT_SINGLE ctx = PILOT_FORGE_SINGLE(AVCodecContext *, avcodec_alloc_context3(codec));
    if (!ctx) {
        return false;
    }
    if (avcodec_parameters_to_context(ctx, par) < 0) {
        AVCodecContext * PILOT_UNSAFE_INDEXABLE tmp = ctx;
        avcodec_free_context(&tmp);
        return false;
    }
    ctx->thread_count = 0; // Auto threads
    if (avcodec_open2(ctx, codec, NULL) < 0) {
        AVCodecContext * PILOT_UNSAFE_INDEXABLE tmp = ctx;
        avcodec_free_context(&tmp);
        return false;
    }

    s->video_dec = ctx;
    s->video_output_kind = PILOT_VIDEO_OUT_SW_NV12;
    return true;
}

static bool open_audio_pipeline(PilotSession * PILOT_SINGLE s, int32_t stream_index) {
    if (s->audio_dec) {
        AVCodecContext * PILOT_UNSAFE_INDEXABLE raw_ac = s->audio_dec;
        avcodec_free_context(&raw_ac);
        s->audio_dec = NULL;
    }
    if (s->swr_ctx) {
        struct SwrContext * PILOT_UNSAFE_INDEXABLE raw_swr = s->swr_ctx;
        swr_free(&raw_swr);
        s->swr_ctx = NULL;
    }
    s->audio_drc_disabled = false;

    AVStream * PILOT_SINGLE ast = get_stream(s->fmt_ctx, stream_index);
    if (!ast || !ast->codecpar) {
        s->active_audio_stream = -1;
        return true;
    }
    AVCodecParameters * PILOT_SINGLE par = PILOT_FORGE_SINGLE(AVCodecParameters *, ast->codecpar);
    if (par->codec_type != AVMEDIA_TYPE_AUDIO) {
        return false;
    }

    const AVCodec * PILOT_SINGLE codec = PILOT_FORGE_SINGLE(const AVCodec *, avcodec_find_decoder(par->codec_id));
    if (!codec) {
        return false;
    }
    AVCodecContext * PILOT_SINGLE ctx = PILOT_FORGE_SINGLE(AVCodecContext *, avcodec_alloc_context3(codec));
    if (!ctx) {
        return false;
    }
    if (avcodec_parameters_to_context(ctx, par) < 0) {
        AVCodecContext * PILOT_UNSAFE_INDEXABLE tmp = ctx;
        avcodec_free_context(&tmp);
        return false;
    }

    // Preserve cinema dynamic range for AC-3 / E-AC-3 (drc_scale=0).
    AVDictionary * PILOT_UNSAFE_INDEXABLE opts = NULL;
    if (par->codec_id == AV_CODEC_ID_AC3 || par->codec_id == AV_CODEC_ID_EAC3) {
        av_dict_set(&opts, "drc_scale", "0", 0);
        s->audio_drc_disabled = true;
    }

    int ret = avcodec_open2(ctx, codec, &opts);
    av_dict_free(&opts);
    if (ret < 0) {
        AVCodecContext * PILOT_UNSAFE_INDEXABLE tmp = ctx;
        avcodec_free_context(&tmp);
        return false;
    }

    int32_t out_rate = (ctx->sample_rate > 0) ? ctx->sample_rate : 48000;
    int32_t in_ch = ctx->ch_layout.nb_channels;
    AVChannelLayout in_layout = {0};
    if (in_ch <= 0) {
        av_channel_layout_default(&in_layout, 2);
    } else {
        av_channel_layout_copy(&in_layout, &ctx->ch_layout);
    }

    // Output 2ch stereo for <= 2 channels, or 6ch 5.1 LPCM for surround tracks.
    AVChannelLayout out_layout = {0};
    if (in_layout.nb_channels > 2) {
        av_channel_layout_default(&out_layout, 6);
    } else {
        av_channel_layout_default(&out_layout, 2);
    }

    struct SwrContext * PILOT_UNSAFE_INDEXABLE raw_swr = NULL;
    enum AVSampleFormat in_fmt = (ctx->sample_fmt != AV_SAMPLE_FMT_NONE) ? ctx->sample_fmt : AV_SAMPLE_FMT_FLTP;
    ret = swr_alloc_set_opts2(
        &raw_swr,
        &out_layout,
        AV_SAMPLE_FMT_FLT,
        out_rate,
        &in_layout,
        in_fmt,
        out_rate,
        0,
        NULL
    );
    av_channel_layout_uninit(&in_layout);

    if (ret < 0 || !raw_swr || swr_init(raw_swr) < 0) {
        av_channel_layout_uninit(&out_layout);
        if (raw_swr) {
            swr_free(&raw_swr);
        }
        AVCodecContext * PILOT_UNSAFE_INDEXABLE tmp = ctx;
        avcodec_free_context(&tmp);
        return false;
    }

    s->audio_dec = ctx;
    s->swr_ctx = PILOT_FORGE_SINGLE(struct SwrContext *, raw_swr);
    s->active_audio_stream = stream_index;
    s->audio_out_sample_rate = out_rate;
    s->audio_out_channels = out_layout.nb_channels;
    av_channel_layout_uninit(&out_layout);

    pilot_audio_clock_reset(&s->audio_clock, out_rate, 100000);
    return true;
}

PilotSession * PILOT_SINGLE pilot_session_open(
    PilotByteSource * PILOT_SINGLE byte_source,
    PilotVideoDecodeMode video_mode,
    int32_t preferred_audio_stream,
    int32_t * PILOT_SINGLE out_error
) {
    if (out_error) {
        *out_error = 0;
    }
    if (!byte_source) {
        if (out_error) *out_error = AVERROR(EINVAL);
        return NULL;
    }

    av_log_set_level(AV_LOG_ERROR);

    PilotSession * PILOT_SINGLE s = calloc(1, sizeof(PilotSession));
    if (!s) {
        if (out_error) *out_error = AVERROR(ENOMEM);
        return NULL;
    }

    s->byte_source = byte_source;
    s->requested_video_mode = video_mode;
    s->active_video_stream = -1;
    s->active_audio_stream = -1;
    s->generation = 1;
    s->audio_generation = 1;
    s->last_video_pts_us = 0;

    if (!ensure_payload_capacity(s, PILOT_INITIAL_PAYLOAD_CAP)) {
        if (out_error) *out_error = AVERROR(ENOMEM);
        pilot_session_close(s);
        return NULL;
    }

    unsigned char * PILOT_UNSAFE_INDEXABLE avio_buf = av_malloc(PILOT_AVIO_BUF_SIZE);
    if (!avio_buf) {
        if (out_error) *out_error = AVERROR(ENOMEM);
        pilot_session_close(s);
        return NULL;
    }

    AVIOContext * PILOT_SINGLE avio = PILOT_FORGE_SINGLE(
        AVIOContext *,
        avio_alloc_context(
            avio_buf,
            PILOT_AVIO_BUF_SIZE,
            0,
            byte_source,
            pilot_avio_read_cb,
            NULL,
            pilot_avio_seek_cb
        )
    );
    if (!avio) {
        av_free(avio_buf);
        if (out_error) *out_error = AVERROR(ENOMEM);
        pilot_session_close(s);
        return NULL;
    }
    avio->seekable = AVIO_SEEKABLE_NORMAL;
    s->avio_ctx = avio;

    AVFormatContext * PILOT_SINGLE fmt = PILOT_FORGE_SINGLE(AVFormatContext *, avformat_alloc_context());
    if (!fmt) {
        if (out_error) *out_error = AVERROR(ENOMEM);
        pilot_session_close(s);
        return NULL;
    }
    fmt->pb = avio;
    fmt->flags |= AVFMT_FLAG_CUSTOM_IO;
    fmt->probesize = 2 * 1024 * 1024;
    fmt->max_analyze_duration = 3 * AV_TIME_BASE;

    AVFormatContext * PILOT_UNSAFE_INDEXABLE raw_fmt = fmt;
    int ret = avformat_open_input(&raw_fmt, NULL, NULL, NULL);
    if (ret < 0) {
        // avformat_open_input frees fmt on failure.
        s->fmt_ctx = NULL;
        if (out_error) *out_error = ret;
        pilot_session_close(s);
        return NULL;
    }
    s->fmt_ctx = PILOT_FORGE_SINGLE(AVFormatContext *, raw_fmt);

    ret = avformat_find_stream_info(s->fmt_ctx, NULL);
    if (ret < 0) {
        if (out_error) *out_error = ret;
        pilot_session_close(s);
        return NULL;
    }

    // Select primary video, audio, and count font attachments without reading whole-file subtitles.
    int32_t first_video = -1;
    int32_t default_video = -1;
    int32_t first_audio = -1;
    int32_t default_audio = -1;

    for (unsigned int i = 0; i < s->fmt_ctx->nb_streams; i++) {
        AVStream * PILOT_SINGLE st = get_stream(s->fmt_ctx, (int32_t)i);
        if (!st || !st->codecpar) continue;
        AVCodecParameters * PILOT_SINGLE par = PILOT_FORGE_SINGLE(AVCodecParameters *, st->codecpar);

        if (par->codec_type == AVMEDIA_TYPE_VIDEO && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
            if (first_video < 0) first_video = (int32_t)i;
            if ((st->disposition & AV_DISPOSITION_DEFAULT) && default_video < 0) default_video = (int32_t)i;
        } else if (par->codec_type == AVMEDIA_TYPE_AUDIO) {
            if (first_audio < 0) first_audio = (int32_t)i;
            if ((st->disposition & AV_DISPOSITION_DEFAULT) && default_audio < 0) default_audio = (int32_t)i;
        } else if (par->codec_type == AVMEDIA_TYPE_ATTACHMENT) {
            if (par->codec_id == AV_CODEC_ID_TTF || par->codec_id == AV_CODEC_ID_OTF) {
                s->font_attachment_count += 1;
            }
        }
    }

    s->active_video_stream = (default_video >= 0) ? default_video : first_video;
    if (preferred_audio_stream >= 0) {
        s->active_audio_stream = preferred_audio_stream;
    } else {
        s->active_audio_stream = (default_audio >= 0) ? default_audio : first_audio;
    }

    s->pkt = PILOT_FORGE_SINGLE(AVPacket *, av_packet_alloc());
    s->stashed_pkt = PILOT_FORGE_SINGLE(AVPacket *, av_packet_alloc());
    s->video_frame = PILOT_FORGE_SINGLE(AVFrame *, av_frame_alloc());
    s->audio_frame = PILOT_FORGE_SINGLE(AVFrame *, av_frame_alloc());
    if (!s->pkt || !s->stashed_pkt || !s->video_frame || !s->audio_frame) {
        if (out_error) *out_error = AVERROR(ENOMEM);
        pilot_session_close(s);
        return NULL;
    }

    if (s->active_video_stream >= 0 && !open_video_pipeline(s)) {
        if (out_error) *out_error = AVERROR_DECODER_NOT_FOUND;
        pilot_session_close(s);
        return NULL;
    }
    if (s->active_audio_stream >= 0 && !open_audio_pipeline(s, s->active_audio_stream)) {
        if (out_error) *out_error = AVERROR_DECODER_NOT_FOUND;
        pilot_session_close(s);
        return NULL;
    }

    return s;
}

void pilot_session_close(PilotSession * PILOT_SINGLE s) {
    if (!s) {
        return;
    }
    if (s->video_dec) {
        AVCodecContext * PILOT_UNSAFE_INDEXABLE raw_vc = s->video_dec;
        avcodec_free_context(&raw_vc);
        s->video_dec = NULL;
    }
    if (s->audio_dec) {
        AVCodecContext * PILOT_UNSAFE_INDEXABLE raw_ac = s->audio_dec;
        avcodec_free_context(&raw_ac);
        s->audio_dec = NULL;
    }
    if (s->sws_ctx) {
        sws_freeContext(s->sws_ctx);
        s->sws_ctx = NULL;
    }
    if (s->swr_ctx) {
        struct SwrContext * PILOT_UNSAFE_INDEXABLE raw_swr = s->swr_ctx;
        swr_free(&raw_swr);
        s->swr_ctx = NULL;
    }
    if (s->pkt) {
        AVPacket * PILOT_UNSAFE_INDEXABLE raw_pkt = s->pkt;
        av_packet_free(&raw_pkt);
        s->pkt = NULL;
    }
    if (s->stashed_pkt) {
        AVPacket * PILOT_UNSAFE_INDEXABLE raw_spkt = s->stashed_pkt;
        av_packet_free(&raw_spkt);
        s->stashed_pkt = NULL;
    }
    if (s->video_frame) {
        AVFrame * PILOT_UNSAFE_INDEXABLE raw_vf = s->video_frame;
        av_frame_free(&raw_vf);
        s->video_frame = NULL;
    }
    if (s->audio_frame) {
        AVFrame * PILOT_UNSAFE_INDEXABLE raw_af = s->audio_frame;
        av_frame_free(&raw_af);
        s->audio_frame = NULL;
    }
    if (s->fmt_ctx) {
        AVFormatContext * PILOT_UNSAFE_INDEXABLE raw_fmt = s->fmt_ctx;
        avformat_close_input(&raw_fmt);
        s->fmt_ctx = NULL;
    }
    if (s->avio_ctx) {
        av_freep(&s->avio_ctx->buffer);
        AVIOContext * PILOT_UNSAFE_INDEXABLE raw_avio = s->avio_ctx;
        avio_context_free(&raw_avio);
        s->avio_ctx = NULL;
    }
    free(s->payload_buf);
    s->payload_buf = NULL;
    s->payload_cap = 0;

    free(s->nv12_y);
    s->nv12_y = NULL;
    s->nv12_y_cap = 0;

    free(s->nv12_uv);
    s->nv12_uv = NULL;
    s->nv12_uv_cap = 0;

    free(s);
}

PilotMediaSummary pilot_session_summary(const PilotSession * PILOT_SINGLE s) {
    PilotMediaSummary out = {0};
    out.duration_us = -1;
    out.active_video_stream = -1;
    out.active_audio_stream = -1;
    if (!s || !s->fmt_ctx) {
        return out;
    }

    if (s->fmt_ctx->duration != AV_NOPTS_VALUE && s->fmt_ctx->duration > 0) {
        out.duration_us = s->fmt_ctx->duration; // AV_TIME_BASE is 1,000,000 us
        out.has_container_duration = true;
    }
    out.active_video_stream = s->active_video_stream;
    out.active_audio_stream = s->active_audio_stream;
    out.stream_count = (int32_t)s->fmt_ctx->nb_streams;
    out.font_attachment_count = s->font_attachment_count;
    out.video_output_kind = s->video_output_kind;
    out.audio_sample_rate = s->audio_out_sample_rate;
    out.audio_channels = s->audio_out_channels;
    out.audio_drc_disabled = s->audio_drc_disabled;

    if (s->fmt_ctx->iformat && s->fmt_ctx->iformat->name) {
        copy_cstr_bounded(s->fmt_ctx->iformat->name, out.format_name, sizeof(out.format_name));
    }

    AVStream * PILOT_SINGLE vst = get_stream(s->fmt_ctx, s->active_video_stream);
    if (vst && vst->codecpar) {
        out.video_width = vst->codecpar->width;
        out.video_height = vst->codecpar->height;
        int idx_cnt = avformat_index_get_entries_count(vst);
        out.video_index_entry_count = idx_cnt;
        out.has_video_index_entries = (idx_cnt > 1);
    }

    return out;
}

size_t pilot_session_streams(
    const PilotSession * PILOT_SINGLE s,
    PilotStreamSummary * PILOT_COUNTED_BY(capacity) out_streams,
    size_t capacity
) {
    if (!s || !s->fmt_ctx || !out_streams || capacity == 0) {
        return 0;
    }

    int32_t ordinals[3] = {0, 0, 0};
    size_t written = 0;

    for (unsigned int i = 0; i < s->fmt_ctx->nb_streams && written < capacity; i++) {
        AVStream * PILOT_SINGLE st = get_stream(s->fmt_ctx, (int32_t)i);
        if (!st || !st->codecpar) continue;
        AVCodecParameters * PILOT_SINGLE par = PILOT_FORGE_SINGLE(AVCodecParameters *, st->codecpar);

        PilotTrackKind kind;
        if (par->codec_type == AVMEDIA_TYPE_VIDEO && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
            kind = PILOT_TRACK_VIDEO;
        } else if (par->codec_type == AVMEDIA_TYPE_AUDIO) {
            kind = PILOT_TRACK_AUDIO;
        } else if (par->codec_type == AVMEDIA_TYPE_SUBTITLE) {
            kind = PILOT_TRACK_SUBTITLE;
        } else {
            continue;
        }

        PilotStreamSummary item = {0};
        item.stream_index = (int32_t)i;
        item.kind = kind;
        item.kind_ordinal = ordinals[(int32_t)kind]++;
        item.is_default = (st->disposition & AV_DISPOSITION_DEFAULT) != 0;
        item.is_forced = (st->disposition & AV_DISPOSITION_FORCED) != 0;
        item.is_commentary = (st->disposition & AV_DISPOSITION_COMMENT) != 0;
        item.is_sdh = (st->disposition & AV_DISPOSITION_HEARING_IMPAIRED) != 0;
        item.width = par->width;
        item.height = par->height;
        item.sample_rate = par->sample_rate;
        item.channels = par->ch_layout.nb_channels;
        item.timebase_num = st->time_base.num;
        item.timebase_den = st->time_base.den;

        const char * PILOT_UNSAFE_INDEXABLE cname = avcodec_get_name(par->codec_id);
        copy_cstr_bounded(cname, item.codec_name, sizeof(item.codec_name));

        AVDictionaryEntry * PILOT_SINGLE lang = PILOT_FORGE_SINGLE(
            AVDictionaryEntry *,
            av_dict_get(st->metadata, "language", NULL, 0)
        );
        if (lang && lang->value) {
            copy_cstr_bounded(lang->value, item.language, sizeof(item.language));
        }

        AVDictionaryEntry * PILOT_SINGLE title = PILOT_FORGE_SINGLE(
            AVDictionaryEntry *,
            av_dict_get(st->metadata, "title", NULL, 0)
        );
        if (title && title->value) {
            copy_cstr_bounded(title->value, item.title, sizeof(item.title));
        }

        out_streams[written++] = item;
    }

    return written;
}

size_t pilot_session_video_extradata_size(const PilotSession * PILOT_SINGLE s) {
    if (!s || !s->fmt_ctx) return 0;
    AVStream * PILOT_SINGLE vst = get_stream(s->fmt_ctx, s->active_video_stream);
    if (!vst || !vst->codecpar || !vst->codecpar->extradata || vst->codecpar->extradata_size <= 0) {
        return 0;
    }
    return (size_t)vst->codecpar->extradata_size;
}

size_t pilot_session_copy_video_extradata(
    const PilotSession * PILOT_SINGLE s,
    uint8_t * PILOT_COUNTED_BY(capacity) out_buf,
    size_t capacity
) {
    if (!s || !s->fmt_ctx || !out_buf || capacity == 0) return 0;
    AVStream * PILOT_SINGLE vst = get_stream(s->fmt_ctx, s->active_video_stream);
    if (!vst || !vst->codecpar || !vst->codecpar->extradata || vst->codecpar->extradata_size <= 0) {
        return 0;
    }
    size_t sz = (size_t)vst->codecpar->extradata_size;
    size_t n = (sz < capacity) ? sz : capacity;
    const uint8_t * PILOT_BIDI_INDEXABLE src = PILOT_FORGE_BIDI(const uint8_t *, vst->codecpar->extradata, sz);
    for (size_t i = 0; i < n; i++) {
        out_buf[i] = src[i];
    }
    return n;
}

static bool try_receive_sw_video(PilotSession * PILOT_SINGLE s, PilotUnitView * PILOT_SINGLE out) {
    if (!s->video_dec) {
        return false;
    }
    AVStream * PILOT_SINGLE vst = get_stream(s->fmt_ctx, s->active_video_stream);
    if (!vst) return false;

    for (;;) {
        int ret = avcodec_receive_frame(s->video_dec, s->video_frame);
        if (ret != 0) {
            return false;
        }

        int64_t best_ts = s->video_frame->best_effort_timestamp;
        int64_t pts_us = (best_ts != AV_NOPTS_VALUE)
            ? pilot_time_to_us(best_ts, vst->time_base.num, vst->time_base.den)
            : (s->last_video_pts_us + 41667LL);

        if (s->preroll_video_active && pts_us < (s->preroll_target_us - PILOT_PREROLL_TOLERANCE_US)) {
            s->preroll_dropped += 1;
            av_frame_unref(s->video_frame);
            continue;
        }
        s->preroll_video_active = false;
        s->last_video_pts_us = pts_us;

        int32_t w = s->video_frame->width;
        int32_t h = s->video_frame->height;
        if (!ensure_nv12_buffers(s, w, h)) {
            av_frame_unref(s->video_frame);
            out->kind = PILOT_UNIT_ERROR;
            out->error_code = AVERROR(ENOMEM);
            return true;
        }

        s->sws_ctx = PILOT_FORGE_SINGLE(
            struct SwsContext *,
            sws_getCachedContext(
                s->sws_ctx,
                w,
                h,
                (enum AVPixelFormat)s->video_frame->format,
                w,
                h,
                AV_PIX_FMT_NV12,
                SWS_BILINEAR,
                NULL,
                NULL,
                NULL
            )
        );
        if (!s->sws_ctx) {
            av_frame_unref(s->video_frame);
            out->kind = PILOT_UNIT_ERROR;
            out->error_code = AVERROR(EINVAL);
            return true;
        }

        uint8_t * PILOT_UNSAFE_INDEXABLE dst_data[4] = {s->nv12_y, s->nv12_uv, NULL, NULL};
        int dst_linesize[4] = {s->nv12_y_stride, s->nv12_uv_stride, 0, 0};

        sws_scale(
            s->sws_ctx,
            (const uint8_t * const *)s->video_frame->data,
            s->video_frame->linesize,
            0,
            h,
            dst_data,
            dst_linesize
        );

        int64_t dur_ticks = (s->video_frame->duration > 0) ? s->video_frame->duration : 0;
        PilotTime dur_time = (dur_ticks > 0)
            ? pilot_rescale_time(dur_ticks, vst->time_base.num, vst->time_base.den, 90000)
            : (PilotTime){.value = 3750, .timescale = 90000, .valid = true};

        out->kind = PILOT_UNIT_VIDEO_NV12;
        out->generation = s->generation;
        out->audio_generation = s->audio_generation;
        out->stream_index = s->active_video_stream;
        out->pts = pilot_rescale_time(pts_us, 1, 1000000, 90000);
        out->dts = (PilotTime){.value = 0, .timescale = 90000, .valid = false};
        out->duration = dur_time;
        out->pts_us = pts_us;
        out->is_keyframe = (s->video_frame->flags & AV_FRAME_FLAG_KEY) != 0;
        out->do_not_display = false;
        out->width = w;
        out->height = h;
        out->y_stride = s->nv12_y_stride;
        out->uv_stride = s->nv12_uv_stride;
        out->payload_size = 0;

        s->video_units_emitted += 1;
        av_frame_unref(s->video_frame);
        return true;
    }
}

static bool try_receive_audio(PilotSession * PILOT_SINGLE s, PilotUnitView * PILOT_SINGLE out) {
    if (!s->audio_dec || !s->swr_ctx) {
        return false;
    }
    AVStream * PILOT_SINGLE ast = get_stream(s->fmt_ctx, s->active_audio_stream);
    if (!ast) return false;

    for (;;) {
        int ret = avcodec_receive_frame(s->audio_dec, s->audio_frame);
        if (ret != 0) {
            return false;
        }

        int64_t raw_ts = s->audio_frame->best_effort_timestamp;
        bool has_pts = (raw_ts != AV_NOPTS_VALUE);
        int64_t container_pts_us = has_pts
            ? pilot_time_to_us(raw_ts, ast->time_base.num, ast->time_base.den)
            : 0;

        if (s->preroll_audio_active && has_pts && container_pts_us < (s->preroll_target_us - PILOT_PREROLL_TOLERANCE_US)) {
            s->preroll_dropped += 1;
            av_frame_unref(s->audio_frame);
            continue;
        }
        s->preroll_audio_active = false;

        int max_out_samples = (int)swr_get_out_samples(s->swr_ctx, s->audio_frame->nb_samples) + 64;
        if (max_out_samples <= 0) {
            av_frame_unref(s->audio_frame);
            continue;
        }

        size_t need_bytes = (size_t)max_out_samples * (size_t)s->audio_out_channels * sizeof(float);
        if (!ensure_payload_capacity(s, need_bytes)) {
            av_frame_unref(s->audio_frame);
            out->kind = PILOT_UNIT_ERROR;
            out->error_code = AVERROR(ENOMEM);
            return true;
        }

        uint8_t * PILOT_UNSAFE_INDEXABLE out_planes[1] = {s->payload_buf};
        int converted = swr_convert(
            s->swr_ctx,
            out_planes,
            max_out_samples,
            (const uint8_t * const *)s->audio_frame->extended_data,
            s->audio_frame->nb_samples
        );
        av_frame_unref(s->audio_frame);

        if (converted <= 0) {
            continue;
        }

        bool was_disc = false;
        PilotTime stamped = pilot_audio_clock_stamp(
            &s->audio_clock,
            container_pts_us,
            has_pts,
            converted,
            &was_disc
        );

        size_t actual_bytes = (size_t)converted * (size_t)s->audio_out_channels * sizeof(float);
        s->payload_len = actual_bytes;

        out->kind = PILOT_UNIT_AUDIO_PCM;
        out->generation = s->generation;
        out->audio_generation = s->audio_generation;
        out->stream_index = s->active_audio_stream;
        out->pts = stamped;
        out->dts = stamped;
        out->duration = (PilotTime){.value = converted, .timescale = s->audio_out_sample_rate, .valid = true};
        out->pts_us = pilot_time_to_us(stamped.value, 1, stamped.timescale);
        out->audio_was_discontinuity = was_disc;
        out->sample_rate = s->audio_out_sample_rate;
        out->channels = s->audio_out_channels;
        out->frame_count = converted;
        out->payload_size = actual_bytes;

        s->audio_units_emitted += 1;
        return true;
    }
}

static int read_next_packet(PilotSession * PILOT_SINGLE s, AVPacket * PILOT_SINGLE dst) {
    if (s->has_stashed_pkt) {
        av_packet_move_ref(dst, s->stashed_pkt);
        s->has_stashed_pkt = false;
        return 0;
    }
    return av_read_frame(s->fmt_ctx, dst);
}

PilotUnitView pilot_session_step(PilotSession * PILOT_SINGLE s) {
    PilotUnitView out = {0};
    out.kind = PILOT_UNIT_ERROR;
    if (!s || !s->fmt_ctx) {
        out.error_code = AVERROR(EINVAL);
        return out;
    }

    for (;;) {
        // 1. Drain any ready decoded software video or audio frames first.
        if (try_receive_sw_video(s, &out)) {
            return out;
        }
        if (try_receive_audio(s, &out)) {
            return out;
        }

        // 2. If demux already hit EOF, flush decoders once then report EOF.
        if (s->demux_eof) {
            if (s->video_dec && !s->video_drain_sent) {
                s->video_drain_sent = true;
                avcodec_send_packet(s->video_dec, NULL);
                continue;
            }
            if (s->audio_dec && !s->audio_drain_sent) {
                s->audio_drain_sent = true;
                avcodec_send_packet(s->audio_dec, NULL);
                continue;
            }
            out.kind = PILOT_UNIT_EOF;
            out.generation = s->generation;
            out.audio_generation = s->audio_generation;
            return out;
        }

        // 3. Pull next demuxed packet.
        av_packet_unref(s->pkt);
        int ret = read_next_packet(s, s->pkt);
        if (ret == AVERROR_EOF) {
            s->demux_eof = true;
            continue;
        }
        if (ret == AVERROR(ECANCELED) || (s->avio_ctx && s->avio_ctx->error == AVERROR(ECANCELED))) {
            av_packet_unref(s->pkt);
            out.kind = PILOT_UNIT_CANCELLED;
            out.generation = s->generation;
            out.audio_generation = s->audio_generation;
            return out;
        }
        if (ret < 0) {
            out.kind = PILOT_UNIT_ERROR;
            out.error_code = ret;
            out.generation = s->generation;
            return out;
        }
        if ((s->pkt->flags & AV_PKT_FLAG_CORRUPT) != 0) {
            av_packet_unref(s->pkt);
            continue;
        }

        int32_t st_idx = s->pkt->stream_index;
        AVStream * PILOT_SINGLE st = get_stream(s->fmt_ctx, st_idx);
        if (!st || !st->codecpar) {
            av_packet_unref(s->pkt);
            continue;
        }

        // Video stream handling
        if (st_idx == s->active_video_stream) {
            if (s->video_output_kind == PILOT_VIDEO_OUT_COMPRESSED_H264 ||
                s->video_output_kind == PILOT_VIDEO_OUT_COMPRESSED_HEVC) {
                bool is_key = (s->pkt->flags & AV_PKT_FLAG_KEY) != 0;
                if (s->waiting_video_keyframe) {
                    if (!is_key) {
                        s->preroll_dropped += 1;
                        av_packet_unref(s->pkt);
                        continue;
                    }
                    s->waiting_video_keyframe = false;
                }

                if (s->pkt->size <= 0 || !s->pkt->data) {
                    av_packet_unref(s->pkt);
                    continue;
                }
                size_t pkt_sz = (size_t)s->pkt->size;
                if (!ensure_payload_capacity(s, pkt_sz)) {
                    av_packet_unref(s->pkt);
                    out.kind = PILOT_UNIT_ERROR;
                    out.error_code = AVERROR(ENOMEM);
                    return out;
                }

                const uint8_t * PILOT_BIDI_INDEXABLE src_bytes =
                    PILOT_FORGE_BIDI(const uint8_t *, s->pkt->data, pkt_sz);
                for (size_t i = 0; i < pkt_sz; i++) {
                    s->payload_buf[i] = src_bytes[i];
                }
                s->payload_len = pkt_sz;

                int64_t raw_pts = (s->pkt->pts != AV_NOPTS_VALUE) ? s->pkt->pts : s->pkt->dts;
                int64_t pts_us = (raw_pts != AV_NOPTS_VALUE)
                    ? pilot_time_to_us(raw_pts, st->time_base.num, st->time_base.den)
                    : (s->last_video_pts_us + 41667LL);
                s->last_video_pts_us = pts_us;

                bool dnd = false;
                if (s->preroll_video_active) {
                    if (pts_us < (s->preroll_target_us - PILOT_PREROLL_TOLERANCE_US)) {
                        dnd = true;
                    } else {
                        s->preroll_video_active = false;
                    }
                }

                PilotTime pts_t = (raw_pts != AV_NOPTS_VALUE)
                    ? pilot_rescale_time(raw_pts, st->time_base.num, st->time_base.den, 90000)
                    : pilot_rescale_time(pts_us, 1, 1000000, 90000);
                PilotTime dts_t = (s->pkt->dts != AV_NOPTS_VALUE)
                    ? pilot_rescale_time(s->pkt->dts, st->time_base.num, st->time_base.den, 90000)
                    : (PilotTime){.value = 0, .timescale = 90000, .valid = false};
                PilotTime dur_t = (s->pkt->duration > 0)
                    ? pilot_rescale_time(s->pkt->duration, st->time_base.num, st->time_base.den, 90000)
                    : (PilotTime){.value = 3750, .timescale = 90000, .valid = true};

                out.kind = PILOT_UNIT_VIDEO_COMPRESSED;
                out.generation = s->generation;
                out.audio_generation = s->audio_generation;
                out.stream_index = st_idx;
                out.pts = pts_t;
                out.dts = dts_t;
                out.duration = dur_t;
                out.pts_us = pts_us;
                out.is_keyframe = is_key;
                out.do_not_display = dnd;
                out.width = st->codecpar->width;
                out.height = st->codecpar->height;
                out.payload_size = pkt_sz;

                s->video_units_emitted += 1;
                av_packet_unref(s->pkt);
                return out;
            } else if (s->video_dec) {
                bool is_key = (s->pkt->flags & AV_PKT_FLAG_KEY) != 0;
                if (s->waiting_video_keyframe) {
                    if (!is_key) {
                        s->preroll_dropped += 1;
                        av_packet_unref(s->pkt);
                        continue;
                    }
                    s->waiting_video_keyframe = false;
                }
                avcodec_send_packet(s->video_dec, s->pkt);
                av_packet_unref(s->pkt);
                continue;
            }
        }

        // Audio stream handling
        if (st_idx == s->active_audio_stream && s->audio_dec) {
            avcodec_send_packet(s->audio_dec, s->pkt);
            av_packet_unref(s->pkt);
            continue;
        }

        // In-band subtitle packet extraction (no whole-file extraction!)
        if (st->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE && s->pkt->size > 0 && s->pkt->data) {
            enum AVCodecID cid = st->codecpar->codec_id;
            if (cid == AV_CODEC_ID_ASS || cid == AV_CODEC_ID_SUBRIP ||
                cid == AV_CODEC_ID_TEXT || cid == AV_CODEC_ID_WEBVTT) {
                size_t sub_sz = (size_t)s->pkt->size;
                if (ensure_payload_capacity(s, sub_sz)) {
                    const uint8_t * PILOT_BIDI_INDEXABLE sub_src =
                        PILOT_FORGE_BIDI(const uint8_t *, s->pkt->data, sub_sz);
                    for (size_t i = 0; i < sub_sz; i++) {
                        s->payload_buf[i] = sub_src[i];
                    }
                    s->payload_len = sub_sz;

                    int64_t sub_pts_us = (s->pkt->pts != AV_NOPTS_VALUE)
                        ? pilot_time_to_us(s->pkt->pts, st->time_base.num, st->time_base.den)
                        : 0;
                    int64_t sub_dur_us = (s->pkt->duration > 0)
                        ? pilot_time_to_us(s->pkt->duration, st->time_base.num, st->time_base.den)
                        : 3000000LL;

                    out.kind = PILOT_UNIT_SUBTITLE_CUE;
                    out.generation = s->generation;
                    out.audio_generation = s->audio_generation;
                    out.stream_index = st_idx;
                    out.pts = pilot_rescale_time(sub_pts_us, 1, 1000000, 90000);
                    out.duration = pilot_rescale_time(sub_dur_us, 1, 1000000, 90000);
                    out.pts_us = sub_pts_us;
                    out.payload_size = sub_sz;

                    s->subtitle_cues_emitted += 1;
                    av_packet_unref(s->pkt);
                    return out;
                }
            }
        }

        av_packet_unref(s->pkt);
    }
}

size_t pilot_session_copy_payload(
    const PilotSession * PILOT_SINGLE s,
    uint8_t * PILOT_COUNTED_BY(capacity) out_buf,
    size_t capacity
) {
    if (!s || !s->payload_buf || !out_buf || capacity == 0) {
        return 0;
    }
    size_t n = (s->payload_len < capacity) ? s->payload_len : capacity;
    if (n > s->payload_cap) {
        n = s->payload_cap;
    }
    for (size_t i = 0; i < n; i++) {
        out_buf[i] = s->payload_buf[i];
    }
    return n;
}

bool pilot_session_copy_nv12(
    const PilotSession * PILOT_SINGLE s,
    uint8_t * PILOT_COUNTED_BY(dst_y_size) dst_y,
    size_t dst_y_size,
    int32_t dst_y_stride,
    uint8_t * PILOT_COUNTED_BY(dst_uv_size) dst_uv,
    size_t dst_uv_size,
    int32_t dst_uv_stride
) {
    if (!s || !s->nv12_y || !s->nv12_uv || !dst_y || !dst_uv) {
        return false;
    }
    if (s->nv12_width <= 0 || s->nv12_height <= 0 || dst_y_stride < s->nv12_width || dst_uv_stride < s->nv12_width) {
        return false;
    }

    size_t row_bytes = (size_t)s->nv12_width;
    size_t y_rows = (size_t)s->nv12_height;
    size_t uv_rows = (size_t)((s->nv12_height + 1) / 2);

    if (y_rows * (size_t)dst_y_stride > dst_y_size || uv_rows * (size_t)dst_uv_stride > dst_uv_size) {
        return false;
    }
    if (y_rows * (size_t)s->nv12_y_stride > s->nv12_y_cap || uv_rows * (size_t)s->nv12_uv_stride > s->nv12_uv_cap) {
        return false;
    }

    for (size_t r = 0; r < y_rows; r++) {
        size_t src_off = r * (size_t)s->nv12_y_stride;
        size_t dst_off = r * (size_t)dst_y_stride;
        for (size_t c = 0; c < row_bytes; c++) {
            dst_y[dst_off + c] = s->nv12_y[src_off + c];
        }
    }
    for (size_t r = 0; r < uv_rows; r++) {
        size_t src_off = r * (size_t)s->nv12_uv_stride;
        size_t dst_off = r * (size_t)dst_uv_stride;
        for (size_t c = 0; c < row_bytes; c++) {
            dst_uv[dst_off + c] = s->nv12_uv[src_off + c];
        }
    }
    return true;
}

bool pilot_session_select_audio(
    PilotSession * PILOT_SINGLE s,
    int32_t stream_index,
    PilotMediaSummary * PILOT_SINGLE out_updated_summary,
    uint64_t * PILOT_SINGLE out_audio_generation
) {
    if (!s || !s->fmt_ctx) {
        return false;
    }
    if (!open_audio_pipeline(s, stream_index)) {
        return false;
    }
    s->audio_generation += 1;
    s->audio_drain_sent = false;
    if (out_updated_summary) {
        *out_updated_summary = pilot_session_summary(s);
    }
    if (out_audio_generation) {
        *out_audio_generation = s->audio_generation;
    }
    return true;
}

static bool probe_first_media_pts(
    PilotSession * PILOT_SINGLE s,
    int64_t * PILOT_SINGLE out_pts_us,
    int32_t * PILOT_SINGLE probe_count
) {
    av_packet_unref(s->stashed_pkt);
    s->has_stashed_pkt = false;

    for (int i = 0; i < 64; i++) {
        AVPacket * PILOT_SINGLE p = s->stashed_pkt;
        int ret = av_read_frame(s->fmt_ctx, p);
        if (ret < 0) {
            return false;
        }
        if (probe_count) *probe_count += 1;

        int32_t st_idx = p->stream_index;
        bool is_primary = (s->active_video_stream >= 0)
            ? (st_idx == s->active_video_stream)
            : (st_idx == s->active_audio_stream);
        if (!is_primary) {
            av_packet_unref(p);
            continue;
        }

        AVStream * PILOT_SINGLE st = get_stream(s->fmt_ctx, st_idx);
        if (!st) {
            av_packet_unref(p);
            continue;
        }
        int64_t raw_ts = (p->pts != AV_NOPTS_VALUE) ? p->pts : p->dts;
        if (raw_ts == AV_NOPTS_VALUE) {
            av_packet_unref(p);
            continue;
        }
        *out_pts_us = pilot_time_to_us(raw_ts, st->time_base.num, st->time_base.den);
        s->has_stashed_pkt = true;
        return true;
    }
    return false;
}

PilotSeekReport pilot_session_seek(PilotSession * PILOT_SINGLE s, int64_t target_us) {
    PilotSeekReport rep = {
        .strategy = PILOT_SEEK_FAILED,
        .target_us = target_us,
        .landed_keyframe_us = -1,
        .generation = 0,
        .probe_packets = 0,
        .error_code = 0,
    };
    if (!s || !s->fmt_ctx || target_us < 0) {
        rep.error_code = AVERROR(EINVAL);
        return rep;
    }

    s->generation += 1;
    s->audio_generation += 1;
    rep.generation = s->generation;
    rep.audio_generation = s->audio_generation;

    pilot_byte_source_resume(s->byte_source);
    if (s->avio_ctx) {
        s->avio_ctx->error = 0;
        s->avio_ctx->eof_reached = 0;
        // Reset read buffer pointers on custom AVIOContext so no stale pre-cancel bytes remain.
        s->avio_ctx->buf_ptr = s->avio_ctx->buf_end;
    }
    av_packet_unref(s->stashed_pkt);
    s->has_stashed_pkt = false;
    s->demux_eof = false;
    s->video_drain_sent = false;
    s->audio_drain_sent = false;

    if (s->video_dec) avcodec_flush_buffers(s->video_dec);
    if (s->audio_dec) avcodec_flush_buffers(s->audio_dec);
    pilot_audio_clock_reset(&s->audio_clock, s->audio_out_sample_rate, 100000);

    // 1. Primary demuxer seek (backward to keyframe <= target_us).
    // Prefer active video stream timebase when present so AVI/MKV seek directly to video keyframes.
    int seek_ret = -1;
    AVStream * PILOT_SINGLE vst = get_stream(s->fmt_ctx, s->active_video_stream);
    if (vst && vst->time_base.num > 0 && vst->time_base.den > 0) {
        int64_t stream_target = pilot_us_to_timebase(target_us, vst->time_base.num, vst->time_base.den);
        seek_ret = avformat_seek_file(
            s->fmt_ctx,
            s->active_video_stream,
            INT64_MIN,
            stream_target,
            stream_target,
            AVSEEK_FLAG_BACKWARD
        );
    } else {
        seek_ret = avformat_seek_file(s->fmt_ctx, -1, INT64_MIN, target_us, target_us, AVSEEK_FLAG_BACKWARD);
    }
    int64_t landed_us = -1;
    bool probed = false;
    if (seek_ret >= 0) {
        probed = probe_first_media_pts(s, &landed_us, &rep.probe_packets);
    }

    // Check if primary seek landed cleanly in [target_us - 6s, target_us + 1.5s].
    bool landed_ok = probed &&
        landed_us <= (target_us + 1500000LL) &&
        (target_us <= 6000000LL || landed_us >= (target_us - 6000000LL));

    if (landed_ok) {
        rep.strategy = PILOT_SEEK_INDEX_DIRECT;
        rep.landed_keyframe_us = landed_us;
    } else {
        // 2. Fallback for unknown-duration / no-Cues containers (e.g. unindexed MKV):
        // Rewind to start (or scan forward from current point if before target), fast-demux without
        // decoding so matroskadec populates its live cluster index, then jump straight to last keyframe <= target.
        if (!probed || landed_us > target_us) {
            av_packet_unref(s->stashed_pkt);
            s->has_stashed_pkt = false;
            avio_flush(s->avio_ctx);
            avformat_seek_file(s->fmt_ctx, -1, INT64_MIN, 0, 0, AVSEEK_FLAG_BACKWARD);
        }

        int32_t primary_stream = (s->active_video_stream >= 0) ? s->active_video_stream : s->active_audio_stream;
        AVStream * PILOT_SINGLE pst = get_stream(s->fmt_ctx, primary_stream);

        int64_t last_kf_stream_ts = AV_NOPTS_VALUE;
        int64_t last_kf_us = 0;

        for (int scan = 0; scan < 200000; scan++) {
            av_packet_unref(s->pkt);
            int r = read_next_packet(s, s->pkt);
            if (r < 0) {
                break;
            }
            rep.probe_packets += 1;
            if (s->pkt->stream_index != primary_stream || !pst) {
                continue;
            }
            int64_t raw_ts = (s->pkt->pts != AV_NOPTS_VALUE) ? s->pkt->pts : s->pkt->dts;
            if (raw_ts == AV_NOPTS_VALUE) {
                continue;
            }
            int64_t pkt_us = pilot_time_to_us(raw_ts, pst->time_base.num, pst->time_base.den);
            bool is_kf = (s->pkt->flags & AV_PKT_FLAG_KEY) != 0 || (s->active_video_stream < 0);

            if (pkt_us <= target_us && is_kf) {
                last_kf_stream_ts = raw_ts;
                last_kf_us = pkt_us;
            }
            if (pkt_us >= target_us) {
                break;
            }
        }
        av_packet_unref(s->pkt);

        if (last_kf_stream_ts != AV_NOPTS_VALUE && pst) {
            int r2 = avformat_seek_file(
                s->fmt_ctx,
                primary_stream,
                INT64_MIN,
                last_kf_stream_ts,
                last_kf_stream_ts,
                AVSEEK_FLAG_BACKWARD
            );
            if (r2 >= 0 && probe_first_media_pts(s, &landed_us, &rep.probe_packets)) {
                rep.strategy = PILOT_SEEK_CLUSTER_SCAN_INDEXED;
                rep.landed_keyframe_us = landed_us;
            } else {
                rep.strategy = PILOT_SEEK_CLUSTER_SCAN_INDEXED;
                rep.landed_keyframe_us = last_kf_us;
            }
        } else {
            rep.strategy = PILOT_SEEK_FAILED;
            rep.error_code = (seek_ret < 0) ? seek_ret : AVERROR_EOF;
            return rep;
        }
    }

    // Configure exact preroll to target_us so first displayed video & audio land cleanly at target.
    // Wait for first keyframe on BOTH HW compressed and SW video so codecs like MPEG-4 never decode stale B/P-frames.
    s->preroll_target_us = target_us;
    s->preroll_video_active = (target_us > 0);
    s->preroll_audio_active = (target_us > 0);
    s->waiting_video_keyframe = (s->active_video_stream >= 0);

    return rep;
}

PilotAudioClockAnchor pilot_session_audio_clock(const PilotSession * PILOT_SINGLE s) {
    PilotAudioClockAnchor empty = {0};
    if (!s) return empty;
    return s->audio_clock;
}

void pilot_session_counters(
    const PilotSession * PILOT_SINGLE s,
    uint64_t * PILOT_SINGLE out_video_units,
    uint64_t * PILOT_SINGLE out_audio_units,
    uint64_t * PILOT_SINGLE out_subtitle_cues,
    uint64_t * PILOT_SINGLE out_preroll_dropped
) {
    if (!s) return;
    if (out_video_units) *out_video_units = s->video_units_emitted;
    if (out_audio_units) *out_audio_units = s->audio_units_emitted;
    if (out_subtitle_cues) *out_subtitle_cues = s->subtitle_cues_emitted;
    if (out_preroll_dropped) *out_preroll_dropped = s->preroll_dropped;
}
