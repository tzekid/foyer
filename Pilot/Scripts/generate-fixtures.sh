#!/usr/bin/env zsh
set -euo pipefail

SCRIPT_DIR="${0:a:h}"
PILOT_DIR="${SCRIPT_DIR:h}"
OUT_DIR="${PILOT_DIR}/Fixtures/generated"

mkdir -p "${OUT_DIR}"

echo "Generating compact synthetic test fixtures in ${OUT_DIR}..."

# 1. Synthetic ASS subtitle with deterministic dialogue lines across the 90s timeline
cat > "${OUT_DIR}/subtitles.ass" <<'EOF'
[Script Info]
Title: Foyer Pilot Synthetic ASS
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Helvetica,44,&H00FFFFFF,&H0000FFFF,&H00000000,&H64000000,0,0,0,0,100,100,0,0,1,2,1,2,20,20,24,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:00.50,0:00:04.00,Default,,0,0,0,,Cue-00s: Pilot Opening Line
Dialogue: 0,0:00:11.50,0:00:15.00,Default,,0,0,0,,Cue-12s: Backward Seek Target Line
Dialogue: 0,0:00:30.50,0:00:34.00,Default,,0,0,0,,Cue-31s: Forward Seek Target Line
Dialogue: 0,0:00:60.00,0:00:65.00,Default,,0,0,0,,Cue-60s: Late Timeline Line
EOF

# Accompanying external leading SRT sidecar (simulating external subtitle preceding embedded streams)
cat > "${OUT_DIR}/mkv_h264_dual_audio_ass.en.srt" <<'EOF'
1
00:00:01,000 --> 00:00:04,000
External Sidecar SRT Cue 1

2
00:00:31,000 --> 00:00:34,000
External Sidecar SRT Cue 2
EOF

# 2. AVI: MPEG-4 Part 2 (Xvid-compatible mpeg4 with B-frames) + 44.1 kHz stereo MP3 (90s)
ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i "testsrc2=size=640x360:rate=24:duration=90" \
    -f lavfi -i "anullsrc=r=44100:cl=stereo:d=90" \
    -c:v mpeg4 -vtag XVID -bf 2 -g 48 -q:v 10 \
    -c:a libmp3lame -ar 44100 -ac 2 -b:a 96k \
    -fflags +bitexact \
    "${OUT_DIR}/avi_mpeg4_mp3_44100.avi"

# 3. MKV: H.264 720p (24fps, B-frames, 2s GOP) + Eng AC-3 5.1 (48kHz) + Deu AAC 2.0 (44.1kHz) + Embedded ASS (90s)
ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i "testsrc2=size=1280x720:rate=24:duration=90" \
    -f lavfi -i "anullsrc=r=48000:cl=5.1:d=90" \
    -f lavfi -i "anullsrc=r=44100:cl=stereo:d=90" \
    -i "${OUT_DIR}/subtitles.ass" \
    -map 0:v:0 -map 1:a:0 -map 2:a:0 -map 3:s:0 \
    -c:v libx264 -preset ultrafast -crf 30 -pix_fmt yuv420p -bf 2 -g 48 -keyint_min 48 \
    -c:a:0 ac3 -ar:a:0 48000 -ac:a:0 6 -b:a:0 192k \
    -c:a:1 aac -ar:a:1 44100 -ac:a:1 2 -b:a:1 96k \
    -c:s copy \
    -metadata:s:a:0 language=eng -metadata:s:a:0 title="English 5.1 AC3" -disposition:a:0 default \
    -metadata:s:a:1 language=deu -metadata:s:a:1 title="Deutsch Stereo AAC" -disposition:a:1 0 \
    -metadata:s:s:0 language=eng -metadata:s:s:0 title="Embedded ASS" \
    -fflags +bitexact \
    "${OUT_DIR}/mkv_h264_dual_audio_ass.mkv"

# 4. Factorial MKV Seek Matrix (bit-identical H.264 + AAC clusters, varying Duration & Cues metadata)
ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i "testsrc2=size=640x360:rate=24:duration=90" \
    -f lavfi -i "anullsrc=r=44100:cl=stereo:d=90" \
    -c:v libx264 -preset ultrafast -crf 30 -pix_fmt yuv420p -bf 2 -g 48 -keyint_min 48 \
    -c:a aac -ar 44100 -ac 2 -b:a 64k \
    -fflags +bitexact \
    "${OUT_DIR}/mkv_matrix_dur_cues.mkv"

# Derive Duration-only/no-Cues and No-Duration/no-Cues by cleanly voiding EBML Cues (0x1C53BB6B)
# and/or Info->Duration (0x4489) in-place, preserving bit-identical Cluster media payloads!
python3 - "${OUT_DIR}/mkv_matrix_dur_cues.mkv" "${OUT_DIR}/mkv_matrix_dur_nocues.mkv" "${OUT_DIR}/mkv_matrix_nodur_nocues.mkv" <<'PYEOF'
import sys

src_path, dur_nocues_path, nodur_nocues_path = sys.argv[1], sys.argv[2], sys.argv[3]
raw = bytearray(open(src_path, "rb").read())

def read_vint_id(buf, pos):
    b = buf[pos]
    for width in range(1, 5):
        mask = 0x80 >> (width - 1)
        if b & mask:
            val = 0
            for i in range(width):
                val = (val << 8) | buf[pos + i]
            return val, width
    raise ValueError(f"Invalid EBML ID at {pos}")

def read_vint_size(buf, pos):
    b = buf[pos]
    for width in range(1, 9):
        mask = 0x80 >> (width - 1)
        if b & mask:
            val = b & (mask - 1)
            for i in range(1, width):
                val = (val << 8) | buf[pos + i]
            unknown = (val == (1 << (7 * width)) - 1)
            return val, width, unknown
    raise ValueError(f"Invalid EBML size at {pos}")

def encode_vint_size(val, width):
    out = bytearray(width)
    for i in range(width - 1, -1, -1):
        out[i] = val & 0xFF
        val >>= 8
    out[0] |= (0x80 >> (width - 1))
    return out

def void_element_inplace(buf, start, total_len):
    # Replace [start, start + total_len) with an EBML Void (0xEC) element of identical byte length.
    if total_len < 2:
        raise ValueError("Element too small to void in-place")
    # Choose size VINT width so 1 (ID 0xEC) + w + payload == total_len
    for w in range(1, 9):
        payload_len = total_len - 1 - w
        if payload_len >= 0 and payload_len < ((1 << (7 * w)) - 1):
            buf[start] = 0xEC
            buf[start + 1 : start + 1 + w] = encode_vint_size(payload_len, w)
            for k in range(start + 1 + w, start + total_len):
                buf[k] = 0x00
            return
    raise ValueError(f"Cannot encode EBML Void for length {total_len}")

def patch_mkv(data, strip_cues=False, strip_duration=False):
    b = bytearray(data)
    pos = 0
    n = len(b)
    # Locate Segment (0x18538067)
    seg_start = None
    seg_end = n
    while pos < n:
        eid, id_w = read_vint_id(b, pos)
        esz, sz_w, unk = read_vint_size(b, pos + id_w)
        hdr = id_w + sz_w
        if eid == 0x18538067:
            seg_start = pos + hdr
            seg_end = n if unk else min(n, seg_start + esz)
            break
        pos += hdr + esz
    assert seg_start is not None, "Segment element not found"

    pos = seg_start
    stripped_cues = 0
    stripped_seekhead = 0
    stripped_dur = 0
    while pos < seg_end:
        eid, id_w = read_vint_id(b, pos)
        esz, sz_w, unk = read_vint_size(b, pos + id_w)
        hdr = id_w + sz_w
        if unk:
            break
        elem_total = hdr + esz
        if strip_cues and eid in (0x1C53BB6B, 0x114D9B74):
            # Void both Cues (0x1C53BB6B) and SeekHead (0x114D9B74) so demuxer sees genuinely zero cues
            void_element_inplace(b, pos, elem_total)
            if eid == 0x1C53BB6B:
                stripped_cues += 1
            else:
                stripped_seekhead += 1
        elif strip_duration and eid == 0x1549A966:
            # Info container: walk children to void Duration (0x4489)
            cpos = pos + hdr
            cend = pos + elem_total
            while cpos < cend:
                cid, cid_w = read_vint_id(b, cpos)
                csz, csz_w, cunk = read_vint_size(b, cpos + cid_w)
                chdr = cid_w + csz_w
                if cunk:
                    break
                if cid == 0x4489:
                    void_element_inplace(b, cpos, chdr + csz)
                    stripped_dur += 1
                cpos += chdr + csz
        pos += elem_total
    print(f"Patched strip_cues={strip_cues} strip_duration={strip_duration} -> cues={stripped_cues}, seekhead={stripped_seekhead}, dur={stripped_dur}")
    if strip_cues: assert stripped_cues == 1 and stripped_seekhead >= 1
    if strip_duration: assert stripped_dur == 1
    return bytes(b)

open(src_path.replace("mkv_matrix_dur_cues.mkv", "mkv_matrix_nodur_cues.mkv"), "wb").write(patch_mkv(raw, strip_duration=True))
open(dur_nocues_path, "wb").write(patch_mkv(raw, strip_cues=True, strip_duration=False))
open(nodur_nocues_path, "wb").write(patch_mkv(raw, strip_cues=True, strip_duration=True))
PYEOF

echo "--- Fixture Sizes ---"
ls -lh "${OUT_DIR}"
du -sh "${OUT_DIR}"
echo "--- ffprobe & ffmpeg astats Silence Verification (MUST be -inf dB on every audio stream) ---"
for f in avi_mpeg4_mp3_44100.avi mkv_h264_dual_audio_ass.mkv mkv_matrix_dur_cues.mkv mkv_matrix_dur_nocues.mkv mkv_matrix_nodur_cues.mkv mkv_matrix_nodur_nocues.mkv; do
    echo ">>> $f"
    ffprobe -hide_banner -v error -show_entries format=format_name,duration:stream=index,codec_type,codec_name,sample_rate,channels:stream_tags=language -of compact "${OUT_DIR}/${f}"
    AUDIO_STREAMS=($(ffprobe -hide_banner -v error -select_streams a -show_entries stream=index -of csv=p=0 "${OUT_DIR}/${f}"))
    for aidx in "${AUDIO_STREAMS[@]}"; do
        STATS="$(ffmpeg -hide_banner -nostats -i "${OUT_DIR}/${f}" -map "0:${aidx}" -af "astats=metadata=0:reset=0" -f null - 2>&1)"
        PEAK="$(printf '%s\n' "${STATS}" | awk '/Overall/{f=1} f && /Peak level dB:/{print $NF; exit}')"
        RMS="$(printf '%s\n' "${STATS}" | awk '/Overall/{f=1} f && /RMS level dB:/{print $NF; exit}')"
        echo "    audio stream 0:${aidx} -> Peak=${PEAK} dB, RMS=${RMS} dB"
        if ! python3 -c "
import sys
def is_silent(val):
    if val == '-inf': return True
    try: return float(val) <= -90.0
    except ValueError: return False
sys.exit(0 if (is_silent(sys.argv[1]) and is_silent(sys.argv[2])) else 1)
" "${PEAK}" "${RMS}"; then
            echo "ERROR: Non-silent audio detected in ${f} stream 0:${aidx} (Peak=${PEAK}, RMS=${RMS})!" >&2
            rm -f "${OUT_DIR}/${f}"
            exit 1
        fi
    done
done
echo "ALL FIXTURES VERIFIED SILENT (<= -90 dBFS digital floor / -inf dB across every audio stream)."
