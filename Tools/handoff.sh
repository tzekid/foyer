#!/bin/bash
# Called by test-local with two isolated simulator IDs. Both application test
# bundles use the same loopback server and exchange no production credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
derived=$1
tv=$2
phone=$3
reports=$4
for target in Foyer FoyerRemote; do
    endpoint=$tv
    if test "$target" = FoyerRemote; then endpoint=$phone; fi
    xcodebuild -project Foyer.xcodeproj -scheme "$target" -destination "id=$endpoint" -derivedDataPath "$derived" \
      -onlyUsePackageVersionsFromResolvedFile -jobs 4 -configuration Debug build-for-testing > "$reports/$target-build.log" 2>&1 ||
        { grep -E 'error:|BUILD FAILED' "$reports/$target-build.log" | head -15; exit 1; }
done
tvPlan=$(find "$derived/Build/Products" -maxdepth 1 -name 'Foyer_appletvsimulator*.xctestrun' -print | head -1)
phonePlan=$(find "$derived/Build/Products" -maxdepth 1 -name 'FoyerRemote_iphonesimulator*.xctestrun' -print | head -1)
test -f "$tvPlan"
test -f "$phonePlan"
xcodebuild test-without-building -xctestrun "$tvPlan" -destination "id=$tv" -only-testing:FoyerTests/Handoff \
    -parallel-testing-enabled NO -resultBundlePath "$reports/TV.xcresult" > "$reports/TV.log" 2>&1 &
first=$!
xcodebuild test-without-building -xctestrun "$phonePlan" -destination "id=$phone" -only-testing:FoyerRemoteTests/Handoff \
    -parallel-testing-enabled NO -resultBundlePath "$reports/iPhone.xcresult" > "$reports/iPhone.log" 2>&1 &
second=$!
rc=0
wait "$first" || rc=1
wait "$second" || rc=1
grep -E 'error:|Test Case|TEST (SUCC|FAIL)' "$reports/TV.log" "$reports/iPhone.log" |cut -c1-245 |tail -14
grep -q 'testOnTV.*passed' "$reports/TV.log" || rc=1
grep -q 'testFromPhone.*passed' "$reports/iPhone.log" || rc=1
exit "$rc"
