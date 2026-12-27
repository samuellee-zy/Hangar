#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lock-build.sh
xcrun swiftc -O -parse-as-library -target arm64-apple-macos26 -module-cache-path .build/module-cache \
  -I .build/generated -Xcc "-fmodule-map-file=$PWD/.build/generated/HangarCoreFFI.modulemap" \
  .build/generated/HangarCore.swift mac/Sources/NativeAction.swift mac/Sources/CalendarReminder.swift mac/Sources/ConnectionCatalog.swift \
  mac/Sources/ConnectionHealth.swift mac/Sources/OAuth.swift acceptance/ConnectionContract.swift \
  acceptance/Contract.swift target/release/libhangar_core.a \
  -o .build/workspace-contract
