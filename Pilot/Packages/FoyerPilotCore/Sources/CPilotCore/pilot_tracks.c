#include "pilot_tracks.h"

#include <ctype.h>
#include <string.h>

static void write_str_bounded(
    const char * PILOT_COUNTED_BY(src_len) src,
    size_t src_len,
    char * PILOT_COUNTED_BY(out_cap) out_buf,
    size_t out_cap
) {
    if (!out_buf || out_cap == 0) {
        return;
    }
    size_t n = (src_len < out_cap - 1) ? src_len : (out_cap - 1);
    for (size_t i = 0; i < n; i++) {
        out_buf[i] = src[i];
    }
    out_buf[n] = '\0';
}

static size_t normalize_token(
    const char * PILOT_COUNTED_BY(in_len) input,
    size_t in_len,
    char * PILOT_COUNTED_BY(out_cap) out_buf,
    size_t out_cap
) {
    if (!out_buf || out_cap == 0) {
        return 0;
    }
    size_t w = 0;
    if (input) {
        for (size_t i = 0; i < in_len && input[i] != '\0'; i++) {
            unsigned char ch = (unsigned char)input[i];
            if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
                if (w == 0) {
                    continue;
                }
                break;
            }
            if (ch == '-' || ch == '_') {
                // Keep primary subtag for languages, skip delimiters in codecs via caller if needed.
                if (w + 1 < out_cap) {
                    out_buf[w++] = (char)ch;
                }
                continue;
            }
            if (w + 1 < out_cap) {
                out_buf[w++] = (char)tolower(ch);
            }
        }
    }
    out_buf[w] = '\0';
    return w;
}

static bool token_eq(const char * PILOT_COUNTED_BY(len) a, size_t len, const char * PILOT_COUNTED_BY(b_len) b, size_t b_len) {
    size_t i = 0;
    while (i < len && i < b_len && a[i] != '\0' && b[i] != '\0') {
        if (a[i] != b[i]) {
            return false;
        }
        i++;
    }
    bool a_end = (i == len || a[i] == '\0');
    bool b_end = (i == b_len || b[i] == '\0');
    return a_end && b_end;
}

#define LIT_EQ(buf, buf_len, lit) token_eq((buf), (buf_len), (lit), sizeof(lit) - 1)
#define WRITE_LIT(out, cap, lit) write_str_bounded((lit), sizeof(lit) - 1, (out), (cap))

void pilot_canonicalize_language(
    const char * PILOT_COUNTED_BY(in_len) input,
    size_t in_len,
    char * PILOT_COUNTED_BY(out_cap) out_buf,
    size_t out_cap
) {
    if (!out_buf || out_cap == 0) {
        return;
    }
    char tmp[16] = {0};
    size_t n = normalize_token(input, in_len, tmp, sizeof(tmp));

    // Trim region subtag (e.g. en-us -> en, pt-br -> pt)
    for (size_t i = 0; i < n; i++) {
        if (tmp[i] == '-' || tmp[i] == '_') {
            tmp[i] = '\0';
            n = i;
            break;
        }
    }

    if (n == 0 || LIT_EQ(tmp, n, "und") || LIT_EQ(tmp, n, "unknown")) {
        WRITE_LIT(out_buf, out_cap, "und");
        return;
    }
    if (LIT_EQ(tmp, n, "en") || LIT_EQ(tmp, n, "eng") || LIT_EQ(tmp, n, "english")) {
        WRITE_LIT(out_buf, out_cap, "eng");
        return;
    }
    if (LIT_EQ(tmp, n, "de") || LIT_EQ(tmp, n, "deu") || LIT_EQ(tmp, n, "ger") || LIT_EQ(tmp, n, "german")) {
        WRITE_LIT(out_buf, out_cap, "deu");
        return;
    }
    if (LIT_EQ(tmp, n, "fr") || LIT_EQ(tmp, n, "fra") || LIT_EQ(tmp, n, "fre") || LIT_EQ(tmp, n, "french")) {
        WRITE_LIT(out_buf, out_cap, "fra");
        return;
    }
    if (LIT_EQ(tmp, n, "es") || LIT_EQ(tmp, n, "spa") || LIT_EQ(tmp, n, "spanish")) {
        WRITE_LIT(out_buf, out_cap, "spa");
        return;
    }
    if (LIT_EQ(tmp, n, "ro") || LIT_EQ(tmp, n, "ron") || LIT_EQ(tmp, n, "rum") || LIT_EQ(tmp, n, "romanian")) {
        WRITE_LIT(out_buf, out_cap, "ron");
        return;
    }
    if (LIT_EQ(tmp, n, "ja") || LIT_EQ(tmp, n, "jpn") || LIT_EQ(tmp, n, "japanese")) {
        WRITE_LIT(out_buf, out_cap, "jpn");
        return;
    }
    if (LIT_EQ(tmp, n, "it") || LIT_EQ(tmp, n, "ita")) {
        WRITE_LIT(out_buf, out_cap, "ita");
        return;
    }
    if (LIT_EQ(tmp, n, "pt") || LIT_EQ(tmp, n, "por")) {
        WRITE_LIT(out_buf, out_cap, "por");
        return;
    }
    if (LIT_EQ(tmp, n, "nl") || LIT_EQ(tmp, n, "nld") || LIT_EQ(tmp, n, "dut")) {
        WRITE_LIT(out_buf, out_cap, "nld");
        return;
    }
    if (LIT_EQ(tmp, n, "pl") || LIT_EQ(tmp, n, "pol")) {
        WRITE_LIT(out_buf, out_cap, "pol");
        return;
    }
    if (LIT_EQ(tmp, n, "ru") || LIT_EQ(tmp, n, "rus")) {
        WRITE_LIT(out_buf, out_cap, "rus");
        return;
    }
    if (LIT_EQ(tmp, n, "zh") || LIT_EQ(tmp, n, "zho") || LIT_EQ(tmp, n, "chi")) {
        WRITE_LIT(out_buf, out_cap, "zho");
        return;
    }
    write_str_bounded(tmp, n, out_buf, out_cap);
}

void pilot_canonicalize_codec(
    const char * PILOT_COUNTED_BY(in_len) input,
    size_t in_len,
    char * PILOT_COUNTED_BY(out_cap) out_buf,
    size_t out_cap
) {
    if (!out_buf || out_cap == 0) {
        return;
    }
    char raw[16] = {0};
    size_t n = normalize_token(input, in_len, raw, sizeof(raw));

    // Strip '-' and '_' for alias matching (e.g. e-ac-3 -> eac3, sub_rip -> subrip)
    char tmp[16] = {0};
    size_t w = 0;
    for (size_t i = 0; i < n; i++) {
        if (raw[i] != '-' && raw[i] != '_') {
            tmp[w++] = raw[i];
        }
    }
    tmp[w] = '\0';

    if (LIT_EQ(tmp, w, "ac3") || LIT_EQ(tmp, w, "a52") || LIT_EQ(tmp, w, "dolbydigital")) {
        WRITE_LIT(out_buf, out_cap, "ac3");
        return;
    }
    if (LIT_EQ(tmp, w, "eac3") || LIT_EQ(tmp, w, "ec3") || LIT_EQ(tmp, w, "ddp")) {
        WRITE_LIT(out_buf, out_cap, "eac3");
        return;
    }
    if (LIT_EQ(tmp, w, "aac") || LIT_EQ(tmp, w, "mp4a") || LIT_EQ(tmp, w, "aaclc")) {
        WRITE_LIT(out_buf, out_cap, "aac");
        return;
    }
    if (LIT_EQ(tmp, w, "mp3") || LIT_EQ(tmp, w, "mp3float") || LIT_EQ(tmp, w, "mp3adu")) {
        WRITE_LIT(out_buf, out_cap, "mp3");
        return;
    }
    if (LIT_EQ(tmp, w, "dts") || LIT_EQ(tmp, w, "dca")) {
        WRITE_LIT(out_buf, out_cap, "dts");
        return;
    }
    if (LIT_EQ(tmp, w, "h264") || LIT_EQ(tmp, w, "avc") || LIT_EQ(tmp, w, "avc1")) {
        WRITE_LIT(out_buf, out_cap, "h264");
        return;
    }
    if (LIT_EQ(tmp, w, "hevc") || LIT_EQ(tmp, w, "h265") || LIT_EQ(tmp, w, "hvc1") || LIT_EQ(tmp, w, "hev1")) {
        WRITE_LIT(out_buf, out_cap, "hevc");
        return;
    }
    if (LIT_EQ(tmp, w, "mpeg4") || LIT_EQ(tmp, w, "xvid") || LIT_EQ(tmp, w, "divx") || LIT_EQ(tmp, w, "mp4v")) {
        WRITE_LIT(out_buf, out_cap, "mpeg4");
        return;
    }
    if (LIT_EQ(tmp, w, "ass") || LIT_EQ(tmp, w, "ssa")) {
        WRITE_LIT(out_buf, out_cap, "ass");
        return;
    }
    if (LIT_EQ(tmp, w, "subrip") || LIT_EQ(tmp, w, "srt")) {
        WRITE_LIT(out_buf, out_cap, "subrip");
        return;
    }
    if (LIT_EQ(tmp, w, "hdmvpgssubtitle") || LIT_EQ(tmp, w, "pgssub") || LIT_EQ(tmp, w, "pgs")) {
        WRITE_LIT(out_buf, out_cap, "pgs");
        return;
    }
    write_str_bounded(tmp, w, out_buf, out_cap);
}

static bool ascii_ci_equal_bounded(
    const char * PILOT_COUNTED_BY(a_len) a,
    size_t a_len,
    const char * PILOT_COUNTED_BY(b_len) b,
    size_t b_len
) {
    size_t i = 0;
    while (i < a_len && i < b_len && a[i] != '\0' && b[i] != '\0') {
        if (tolower((unsigned char)a[i]) != tolower((unsigned char)b[i])) {
            return false;
        }
        i++;
    }
    bool a_end = (i == a_len || a[i] == '\0');
    bool b_end = (i == b_len || b[i] == '\0');
    return a_end && b_end;
}

static int32_t score_pair(
    const PilotServerTrack * PILOT_SINGLE s,
    int32_t resolved_embedded_ordinal,
    const PilotContainerTrack * PILOT_SINGLE c
) {
    if (s->kind != c->kind) {
        return -10000;
    }

    int32_t score = 0;

    char s_lang[16] = {0};
    char c_lang[16] = {0};
    pilot_canonicalize_language(s->language, sizeof(s->language), s_lang, sizeof(s_lang));
    pilot_canonicalize_language(c->language, sizeof(c->language), c_lang, sizeof(c_lang));

    bool s_lang_known = !LIT_EQ(s_lang, sizeof(s_lang), "und");
    bool c_lang_known = !LIT_EQ(c_lang, sizeof(c_lang), "und");
    if (s_lang_known && c_lang_known) {
        if (token_eq(s_lang, sizeof(s_lang), c_lang, sizeof(c_lang))) {
            score += 45;
        } else {
            score -= 50;
        }
    }

    char s_codec[16] = {0};
    char c_codec[16] = {0};
    pilot_canonicalize_codec(s->codec, sizeof(s->codec), s_codec, sizeof(s_codec));
    pilot_canonicalize_codec(c->codec, sizeof(c->codec), c_codec, sizeof(c_codec));
    if (s_codec[0] != '\0' && c_codec[0] != '\0') {
        if (token_eq(s_codec, sizeof(s_codec), c_codec, sizeof(c_codec))) {
            score += 35;
        } else {
            score -= 40;
        }
    }

    if (s->kind == PILOT_TRACK_AUDIO && s->channels > 0 && c->channels > 0) {
        if (s->channels == c->channels) {
            score += 25;
        } else {
            score -= 25;
        }
    }

    if (s->is_forced == c->is_forced) {
        score += 10;
    } else {
        score -= 15;
    }
    if (s->is_commentary == c->is_commentary) {
        score += 10;
    } else {
        score -= 15;
    }
    if (s->is_sdh == c->is_sdh) {
        score += 8;
    } else {
        score -= 10;
    }
    if (s->is_default == c->is_default) {
        score += 5;
    }

    if (s->title[0] != '\0' && c->title[0] != '\0') {
        if (ascii_ci_equal_bounded(s->title, sizeof(s->title), c->title, sizeof(c->title))) {
            score += 20;
        }
    }

    if (resolved_embedded_ordinal >= 0 && c->kind_ordinal >= 0) {
        if (resolved_embedded_ordinal == c->kind_ordinal) {
            score += 15;
        }
    }

    return score;
}

size_t pilot_match_tracks(
    const PilotServerTrack * PILOT_COUNTED_BY(server_count) server_tracks,
    size_t server_count,
    const PilotContainerTrack * PILOT_COUNTED_BY(container_count) container_tracks,
    size_t container_count,
    PilotTrackMatchResult * PILOT_COUNTED_BY(result_capacity) out_results,
    size_t result_capacity
) {
    if (!out_results || result_capacity == 0) {
        return 0;
    }

    size_t count = (server_count < result_capacity) ? server_count : result_capacity;
    if (!server_tracks || count == 0) {
        return 0;
    }

    // Track auto-derived embedded ordinals independently per kind (strictly ignoring external sidecars).
    int32_t kind_counters[3] = {0, 0, 0};
    int32_t embedded_ordinals[128] = {0};
    bool container_used[128] = {false};

    size_t capped_server = (count <= 128) ? count : 128;
    size_t capped_container = (container_count <= 128) ? container_count : 128;

    for (size_t i = 0; i < count; i++) {
        out_results[i].server_index = server_tracks[i].server_index;
        out_results[i].container_stream_index = -1;
        out_results[i].confidence_score = 0;
        out_results[i].matched = false;
        out_results[i].ambiguous = false;
        out_results[i].is_external = server_tracks[i].is_external;

        if (i < capped_server) {
            if (server_tracks[i].is_external) {
                embedded_ordinals[i] = -1;
            } else if (server_tracks[i].embedded_ordinal >= 0) {
                embedded_ordinals[i] = server_tracks[i].embedded_ordinal;
            } else {
                int32_t k = (int32_t)server_tracks[i].kind;
                if (k >= 0 && k < 3) {
                    embedded_ordinals[i] = kind_counters[k]++;
                } else {
                    embedded_ordinals[i] = -1;
                }
            }
        }
    }

    if (!container_tracks || capped_container == 0) {
        return count;
    }

    // Greedy 1:1 matching in descending score order with explicit tie/ambiguity detection.
    bool server_done[128] = {false};
    for (size_t step = 0; step < capped_server; step++) {
        int32_t best_score = -100000;
        size_t best_s = capped_server;
        size_t best_c = capped_container;
        bool best_tied = false;

        for (size_t s_idx = 0; s_idx < capped_server; s_idx++) {
            if (server_done[s_idx] || server_tracks[s_idx].is_external) {
                continue;
            }

            int32_t local_best = -100000;
            size_t local_c = capped_container;
            int32_t local_ties = 0;

            for (size_t c_idx = 0; c_idx < capped_container; c_idx++) {
                if (container_used[c_idx]) {
                    continue;
                }
                int32_t sc = score_pair(
                    &server_tracks[s_idx],
                    embedded_ordinals[s_idx],
                    &container_tracks[c_idx]
                );
                if (sc <= 0) {
                    continue;
                }
                if (sc > local_best) {
                    local_best = sc;
                    local_c = c_idx;
                    local_ties = 1;
                } else if (sc == local_best) {
                    local_ties += 1;
                }
            }

            if (local_c < capped_container && local_best > best_score) {
                best_score = local_best;
                best_s = s_idx;
                best_c = local_c;
                best_tied = (local_ties > 1);
            }
        }

        if (best_s == capped_server || best_c == capped_container) {
            break;
        }

        server_done[best_s] = true;
        if (best_tied) {
            out_results[best_s].ambiguous = true;
            out_results[best_s].confidence_score = best_score;
            continue;
        }

        container_used[best_c] = true;
        out_results[best_s].container_stream_index = container_tracks[best_c].container_stream_index;
        out_results[best_s].confidence_score = best_score;
        out_results[best_s].matched = true;
    }

    return count;
}
