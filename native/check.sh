#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tools="$PWD/.build/toolchain"
if [[ -x "$tools/cargo/bin/cargo" ]]; then
  export CARGO_HOME="$tools/cargo" RUSTUP_HOME="$tools/rustup" PATH="$tools/cargo/bin:$PATH"
fi
export MACOSX_DEPLOYMENT_TARGET=26.0
export HANGAR_NATIVE_APP_DIR="${HANGAR_NATIVE_APP_DIR:-$PWD/.build/check}"
cargo test --release --locked
./build.sh --candidate
node acceptance/drafts.mjs "$HANGAR_NATIVE_APP_DIR/Hangar.app/Contents/Resources"
helpers/whatsapp/build.sh --test
xcrun swiftc -parse-as-library -target arm64-apple-macos26 -module-cache-path .build/module-cache \
  acceptance/PushContract.swift push/Registration.swift push/Receiver.swift -o .build/push-contract
.build/push-contract "$HANGAR_NATIVE_APP_DIR/Hangar.app/Contents/Resources"
acceptance/build-contract.sh
acceptance/build-placement-contract.sh
python3 -B acceptance/workspace.py --native "$HANGAR_NATIVE_APP_DIR/Hangar.app" --output .build/workspace-check.json
python3 -B acceptance/workflows.py --chat-files
python3 -B acceptance/workflows.py --in-process
python3 -B acceptance/switching.py --in-process
python3 -B acceptance/pane_controls.py --no-capture
