#!/bin/bash
# Disposable Jellyfin and FileList lab. Every media track contains digital silence.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
lab=$(mktemp -d "$PWD/.build/lab.XXXXXXXX")
tag="foyer-${lab##*.}"
jelly=
origin=
sim=
phone=
helper=
podman_lab() {
    podman --connection "${PODMAN_CONNECTION:-podman-machine-default-root}" "$@"
}
clean_up() {
    set +e
    if test -n "$helper"; then kill "$helper" 2>/dev/null; fi
    if test -n "$phone"; then xcrun simctl shutdown "$phone" >/dev/null 2>&1; xcrun simctl delete "$phone"; fi
    if test -n "$sim"; then xcrun simctl shutdown "$sim" >/dev/null 2>&1; xcrun simctl delete "$sim"; fi
    if test -n "$origin"; then podman_lab rm --force "$origin" >/dev/null; fi
    if test -n "$jelly"; then podman_lab rm --force "$jelly" >/dev/null; fi
    rm -r "$lab"
}
trap clean_up EXIT
mkdir -p "$lab"/{source,config,cache,data,logs} "$lab/media/Offset (2023)" "$lab/media/Pattern (2023)"
caption="$lab/media/Offset (2023)/Offset (2023).en.srt"
printf '1\n00:00:01,000 --> 00:01:30,000\nTrack B • Síne\n' > "$caption"
printf 'http://127.0.0.1:18877/offset.mkv\n' > "$lab/media/Offset (2023)/Offset (2023).strm"
printf 'http://127.0.0.1:18877/range.avi\n' > "$lab/media/Pattern (2023)/Pattern (2023).strm"
ffmpeg -v error -f lavfi -i 'testsrc2=size=640x360:rate=24:duration=120' \
    -f lavfi -i 'anullsrc=r=44100:cl=stereo' -shortest -vtag XVID -c:v mpeg4 -q:v 5 -c:a libmp3lame "$lab/source/range.avi"
ffmpeg -v error -f lavfi -i 'testsrc2=size=960x540:rate=24000/1001:duration=95' \
    -f lavfi -i 'anullsrc=r=48000:cl=5.1:d=95' -f lavfi -i 'anullsrc=r=44100:cl=stereo:d=95' -i "$caption" \
    -map 0:v:0 -map 1:a -map 2:a -map 3:s -c:v libx264 -preset ultrafast -crf 26 -c:s ass -c:a:0 ac3 -c:a:1 aac \
    -metadata:s:a:0 language=eng -metadata:s:a:1 language=deu -metadata:s:s:0 language=eng \
    -disposition:a:0 default -disposition:a:1 0 "$lab/source/offset.mkv"
Tools/media-matrix.sh "$lab"
# The unprivileged media origin can read only the generated samples mounted
# below. Keep the parent and all sign-in state private to this process.
chmod 755 "$lab/source"
chmod 644 "$lab/source/"*
swift Tools/fixture-art.swift "$lab/media"
jelly=$(podman_lab run -d --name "$tag-server" --user "$(id -u):1000" -p 127.0.0.1:18886:8096 \
    -v "$lab:/lab:rw" -e JELLYFIN_DATA_DIR=/lab/data -e JELLYFIN_LOG_DIR=/lab/logs \
    -e JELLYFIN_CONFIG_DIR=/lab/config -e JELLYFIN_CACHE_DIR=/lab/cache \
    docker.io/jellyfin/jellyfin@sha256:2038fe038ab3876a80f6e7b7e0aef6607b032c7dc0c9b3ad3296d0b2eba3bbb5)
origin=$(podman_lab run -d --name "$tag-media" --network "container:$jelly" -v "$lab/source:/usr/share/nginx/html:ro" \
    docker.io/library/nginx@sha256:a8fb18930226142341addf4d27fec1a9960d21391d1240e3ece1a2b694624ec8 \
    sh -c 'sed -i s/80\;/18877\;/g /etc/nginx/conf.d/default.conf; exec nginx -g "daemon off;"')
if test "${1:-}" = --handoff; then export FOYER_HANDOFF=1; fi
python3 Tools/fixture.py &
helper=$!
FOYER_LAB="$lab" python3 Tools/prepare-lab.py
kill -0 "$helper"
sim=$(xcrun simctl create "$tag" com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-1080p \
    "${TVOS_RUNTIME:-com.apple.CoreSimulator.SimRuntime.tvOS-26-4}")
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim"
if test "${1:-}" = --remote; then
    # Simulator clicks use their own sound service. Scope both controls to the
    # fresh guest and refuse to send a remote press until silence is verified.
    xcrun devicectl device settings audio -d "$sim" --volume 0
    xcrun devicectl device info audio -d "$sim" --json-output "$lab/audio.json" >/dev/null
    test "$(plutil -extract result.volume raw -o - "$lab/audio.json")" = 0
    service=com.apple.audio.systemsoundserver-simd
    xcrun simctl spawn "$sim" launchctl disable "system/$service"
    xcrun simctl spawn "$sim" launchctl bootout "system/$service"
    xcrun simctl spawn "$sim" launchctl print-disabled system | grep -F "$service" | grep disabled
    xcrun simctl spawn "$sim" launchctl list > "$lab/guest-services"
    if grep -Fq systemsoundserver "$lab/guest-services"; then exit 1; fi
    xcodebuild -project Foyer.xcodeproj -scheme FoyerDownloads -destination "id=$sim" \
        -derivedDataPath "${DERIVED_DATA:-$PWD/.build/Tests}" -onlyUsePackageVersionsFromResolvedFile \
        -jobs 3 -configuration Debug -parallel-testing-enabled NO test
    exit 0
fi
xcodebuild -project Foyer.xcodeproj -scheme Foyer -destination "id=$sim" \
    -derivedDataPath "${DERIVED_DATA:-$PWD/.build/Tests}" -onlyUsePackageVersionsFromResolvedFile \
    -jobs 3 -configuration Debug -only-testing:FoyerTests/Connection -only-testing:FoyerTests/AmbienceTests -parallel-testing-enabled NO test
if test "${1:-}" = --handoff; then
    phone=$(xcrun simctl create "$tag-phone" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro \
        "${IOS_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-26-4}")
    xcrun simctl boot "$phone"
    xcrun simctl bootstatus "$phone"
    ./Tools/handoff.sh "${DERIVED_DATA:-$PWD/.build/Tests}" "$sim" "$phone" "$lab"
fi
