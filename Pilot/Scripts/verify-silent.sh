#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
state=$(mktemp -d "$PWD/.build-run.XXXXXX")
sim=
pid=
cleanup() {
    set +e
    if test -n "$pid"; then kill "$pid" 2>/dev/null; fi
    if test -n "$sim"; then xcrun simctl shutdown "$sim" >/dev/null 2>&1; xcrun simctl delete "$sim"; fi
    rm -r "$state"
}
trap cleanup EXIT
./Scripts/bootstrap-deps.sh
./Scripts/generate-fixtures.sh
xcodegen generate
xcodebuild -project FoyerPilot.xcodeproj -scheme FoyerPilot -resolvePackageDependencies -derivedDataPath "$PWD/DerivedData"
sim=$(xcrun simctl create "Foyer silent playback lab" com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-4K \
    "${TVOS_RUNTIME:-com.apple.CoreSimulator.SimRuntime.tvOS-26-4}")
python3 ./Scripts/range_origin.py ./Fixtures/generated "$state/port" &
pid=$!
for n in {1..100}; do test -s "$state/port" && break; sleep 0.1; done
port=$(cat "$state/port")
kill -0 "$pid"
TEST_RUNNER_PILOT_FIXTURES_DIR="$PWD/Fixtures/generated" \
TEST_RUNNER_PILOT_ORIGIN_URL="http://127.0.0.1:$port" \
xcodebuild test -project FoyerPilot.xcodeproj -scheme FoyerPilot \
    -destination "id=$sim" -parallel-testing-enabled NO -jobs 3 \
    -derivedDataPath "$PWD/DerivedData" EXCLUDED_ARCHS=x86_64 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES
