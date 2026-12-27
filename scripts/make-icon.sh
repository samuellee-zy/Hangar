#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=native/.build
mkdir -p "$out/module-cache"
stage=$(mktemp -d "$out/.icon.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Hangar.iconset"
xcrun swift -module-cache-path "$out/module-cache" scripts/make-icon.swift "$stage/Hangar.iconset"
iconutil -c icns "$stage/Hangar.iconset" -o "$stage/Hangar.icns"
mv -f "$stage/Hangar.icns" "$out/Hangar.icns"
