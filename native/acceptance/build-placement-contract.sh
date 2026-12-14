#!/bin/bash
# Link a window-event driver against the production host and CEF. Only the entry point changes.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build"
fixture="$out/placement-contract"
app="$fixture/Hangar.app"
mkdir -p "$fixture"
base="${HANGAR_NATIVE_APP_DIR:-$out}/Hangar.app"
# Refresh all generated JS, schemas, CEF and helpers, including on incremental runs.
ditto "$base" "$app"
sources=()
for file in mac/Sources/*.swift; do
  [[ "$file" == mac/Sources/HangarApp.swift ]] || sources+=("$file")
done
sed '/^@main$/d' mac/Sources/HangarApp.swift > "$fixture/HangarApp.swift"
obj="$(cat "$out/cef-object-path")"
xcrun swiftc -target arm64-apple-macos26 -parse-as-library -Onone -module-cache-path "$out/module-cache" \
  -I "$out/generated" -Xcc "-fmodule-map-file=$out/generated/HangarCoreFFI.modulemap" \
  -D CEF_COMPARISON -D NATIVE_RELEASE -import-objc-header chromium/Chromium.h \
  "$out/generated/HangarCore.swift" "${sources[@]}" "$fixture/HangarApp.swift" acceptance/PlacementContract.swift acceptance/PaneControlsContract.swift acceptance/SwitchingInput.swift \
  chromium/ChromiumPane.swift chromium/SleepingEndpoints.swift push/*.swift target/release/libhangar_core.a \
  "$obj/Chromium.o" "$obj/Filters.o" "$obj/cef-wrapper.a" -lc++ -framework AVFoundation -framework JavaScriptCore \
  -o "$app/Contents/MacOS/Hangar"
codesign --force --sign - "$app"
