#!/bin/bash
# Link a window-event driver against the selected host and CEF. On a
# disposable build keep the real Okta launcher out of both test binaries.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lock-build.sh
out="$PWD/.build"
fixture="$out/placement-contract"
mkdir -p "$fixture"
staging=$(mktemp -d "$fixture/.placement-build.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/Hangar.app"
base="${HANGAR_NATIVE_APP_DIR:-$out}/Hangar.app"
# Start from an empty directory so removed resources cannot survive an incremental run.
ditto "$base" "$app"
sources=()
for file in mac/Sources/*.swift; do
  [[ "$file" == mac/Sources/HangarApp.swift ]] || sources+=("$file")
done
sed '/^@main$/d' mac/Sources/HangarApp.swift > "$staging/HangarApp.swift"
obj="$(cat "$out/cef-object-path")"
browser_object="$obj/Chromium.o"
if [[ "$(plutil -extract CFBundleIdentifier raw "$base/Contents/Info.plist")" == dev.hangar.mac.fixture ]]; then
  browser_object="$obj/ChromiumFixture.o"
  sources+=(-D HANGAR_FIXTURE acceptance/XVideoContract.swift)
fi
xcrun swiftc -target arm64-apple-macos26 -parse-as-library -Onone -module-cache-path "$out/module-cache" \
  -I "$out/generated" -Xcc "-fmodule-map-file=$out/generated/HangarCoreFFI.modulemap" \
  -D CEF_COMPARISON -D NATIVE_RELEASE -import-objc-header chromium/Chromium.h \
  "$out/generated/HangarCore.swift" "${sources[@]}" "$staging/HangarApp.swift" acceptance/PlacementContract.swift acceptance/PaneControlsContract.swift acceptance/SwitchingInput.swift \
  chromium/ChromiumPane.swift chromium/SleepingEndpoints.swift push/*.swift target/release/libhangar_core.a \
  "$browser_object" "$obj/Filters.o" "$obj/cef-wrapper.a" -lc++ -framework AVFoundation -framework JavaScriptCore \
  -o "$app/Contents/MacOS/Hangar"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
python3 -B scripts/publish-bundle.py "$app" "$fixture/Hangar.app"
