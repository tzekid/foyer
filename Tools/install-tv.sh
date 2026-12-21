#!/bin/bash
# Paired Apple TV only. Never fall through to a simulator or to a different target.
set -euo pipefail
cd "$(dirname "$0")/.."
state=$(mktemp -d "$PWD/.install.XXXXXXXX")
trap 'rm -r "$state"' EXIT
xcrun devicectl list devices --json-output "$state/devices.json" >/dev/null
python3 Tools/destination.py "$state/devices.json" > "$state/destination"
target=$(sed -n '1p' "$state/destination")
device=$(sed -n '2p' "$state/destination")
team=$(sed -n '3p' "$state/destination")
derived="$PWD/.build/AppleTV"
app="$derived/Build/Products/Release-appletvos/Foyer.app"
xcodebuild -project Foyer.xcodeproj -scheme Foyer -destination "platform=tvOS,id=$target" \
    -configuration Release -derivedDataPath "$derived" -onlyUsePackageVersionsFromResolvedFile \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration -jobs 4 \
    CODE_SIGN_STYLE=Automatic "DEVELOPMENT_TEAM=$team" build
codesign --verify --strict --deep "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = dev.example.foyer
xcrun devicectl device install app --device "$device" "$app"
xcrun devicectl device info apps --device "$device" --json-output "$state/apps.json" >/dev/null
python3 - "$state/apps.json" <<'PY'
import json,sys
entries=json.load(open(sys.argv[1]))['result']['apps']
if not any(x.get('bundleIdentifier')=='dev.example.foyer' for x in entries):
    sys.exit('Installation could not be verified.')
print('Foyer is installed. Open it on your Apple TV to connect.')
PY
