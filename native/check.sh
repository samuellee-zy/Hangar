#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
  "") focus=true;;
  --without-focus) focus=false;;
  *) echo "Usage: native/check.sh [--without-focus]" >&2; exit 2;;
esac
tools="$PWD/.build/toolchain"
if [[ -x "$tools/cargo/bin/cargo" ]]; then
  # Cargo's template macros resolve includes relative to the physical registry path.
  export CARGO_HOME="$(cd "$tools/cargo" && pwd -P)"
  export RUSTUP_HOME="$(cd "$tools/rustup" && pwd -P)"
  export PATH="$CARGO_HOME/bin:$PATH"
fi
export MACOSX_DEPLOYMENT_TARGET=26.0
export HANGAR_NATIVE_APP_DIR="${HANGAR_NATIVE_APP_DIR:-$PWD/.build/check}"
cargo test --release --locked
./build.sh --fixture
python3 -B acceptance/package_checks.py
node acceptance/drafts.mjs "$HANGAR_NATIVE_APP_DIR/Hangar.app/Contents/Resources"
node acceptance/x-video.mjs "$HANGAR_NATIVE_APP_DIR/Hangar.app/Contents/Resources"
xcrun swiftc -parse-as-library -target arm64-apple-macos26 -D CEF_COMPARISON -module-cache-path .build/module-cache \
  acceptance/XVideoContract.swift mac/Sources/XVideoIndex.swift mac/Sources/XVideoPlayer.swift -o .build/video-contract
.build/video-contract --local
node acceptance/push-wire.mjs "$HANGAR_NATIVE_APP_DIR/Hangar.app/Contents/Resources"
helpers/whatsapp/build.sh --test
xcrun swiftc -parse-as-library -target arm64-apple-macos26 -module-cache-path .build/module-cache \
  acceptance/PushContract.swift push/Registration.swift push/Receiver.swift -o .build/push-contract
.build/push-contract "$HANGAR_NATIVE_APP_DIR/Hangar.app/Contents/Resources"
xcrun swiftc -parse-as-library -target arm64-apple-macos26 -module-cache-path .build/module-cache \
  acceptance/CredentialContract.swift mac/Sources/ConnectorCredentials.swift -o .build/credential-contract
.build/credential-contract
xcrun swiftc -parse-as-library -target arm64-apple-macos26 -module-cache-path .build/module-cache \
  -D CEF_COMPARISON acceptance/OktaVerifyContract.swift mac/Sources/OktaVerify.swift -o .build/okta-contract
.build/okta-contract
acceptance/build-contract.sh
.build/workspace-contract profiles "$HANGAR_NATIVE_APP_DIR/Hangar.app/Contents/Resources/catalog.json"
acceptance/build-placement-contract.sh
python3 -B acceptance/control_socket.py
python3 -B acceptance/profile_lifecycle.py
python3 -B acceptance/transport.py
python3 -B acceptance/catalog_pages.py --errors
python3 -B acceptance/workspace_sso.py
python3 -B acceptance/okta_verify.py
python3 -B acceptance/okta_controls.py
if $focus; then python3 -B acceptance/okta_controls.py --system-focus; fi
python3 -B acceptance/workspace_reauth.py
python3 -B acceptance/x_video.py
python3 -B acceptance/idle_logins.py --app "$HANGAR_NATIVE_APP_DIR/Hangar.app" --catalog
python3 -B acceptance/pane_controls.py --appearance sidebar --no-capture
python3 -B acceptance/placement.py --sidebar-only
if ! $focus; then
  # Run actual Mac windows. Accessibility actions and window-targeted key
  # events don't require macOS to give the web editor keyboard focus.
  for theme in light dark; do
    python3 -B acceptance/add_connections.py --controls-only --theme "$theme" --capture .build/connection-sheets
  done
  python3 -B acceptance/add_connections.py --window-keys --theme dark
  python3 -B acceptance/workspace.py --without-focus --native "$HANGAR_NATIVE_APP_DIR/Hangar.app" --output .build/workspace-windowed.json
  python3 -B acceptance/workflows.py --invite-variants
  python3 -B acceptance/workflows.py --chat-files --verify-store B
  python3 -B acceptance/pane_controls.py --no-capture --window-keys
  echo "Completed the windowed subset. Run native/check.sh on an unlocked desktop for editor focus, returning tabs, calls and key-window menus."
  exit 0
fi
python3 -B acceptance/add_connections.py
python3 -B acceptance/workspace.py --native "$HANGAR_NATIVE_APP_DIR/Hangar.app" --output .build/workspace-check.json
python3 -B acceptance/workflows.py --chat-files
python3 -B acceptance/workflows.py --in-process
python3 -B acceptance/switching.py --in-process
python3 -B acceptance/pane_controls.py --no-capture
