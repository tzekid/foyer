#!/bin/bash
# Every sample contains digital silence. Test-pattern frames are generated locally.
set -euo pipefail
lab=$1
sample() {
    local id=$1 ext=$2 audio=$3
    shift 3
    local output="$lab/source/$id.$ext"
    ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=480x272:rate=24:duration=16' \
        -f lavfi -i 'anullsrc=r=48000:cl=stereo:d=16' \
        -map 0:v:0 -map 1:a -threads 2 -c:a "$audio" "$@" -t 16 "$output"
    mkdir -p "$lab/media/$id (2026)"
    printf 'http://127.0.0.1:18877/%s.%s\n' "$id" "$ext" > "$lab/media/$id (2026)/$id (2026).strm"
}
sample Harbor mkv eac3 -c:v libx265 -preset ultrafast -pix_fmt yuv420p10le -x265-params 'log-level=error:pools=2:keyint=48'
sample Indigo mp4 aac -c:v libx264 -preset ultrafast -movflags +faststart
sample Tidal ts ac3 -c:v mpeg2video -b:v 1M
sample Orchid mkv flac -c:v libsvtav1 -preset 12 -crf 38 -svtav1-params 'lp=2'
sample Glade mkv dca -c:v libx264 -preset ultrafast -strict -2
sample Lantern mkv truehd -c:v libx264 -preset ultrafast -strict -2
