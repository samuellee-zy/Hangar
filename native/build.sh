#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
[[ "$(uname -m)" == arm64 ]] || { echo "An Apple Silicon Mac is required." >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=26.0
out="$PWD/.build"
if [[ -x "$out/toolchain/cargo/bin/cargo" ]]; then
  # Cargo's template macros resolve includes relative to the physical registry path.
  export CARGO_HOME="$(cd "$out/toolchain/cargo" && pwd -P)"
  export RUSTUP_HOME="$(cd "$out/toolchain/rustup" && pwd -P)"
  export PATH="$CARGO_HOME/bin:$PATH"
fi
app_name="Hangar Native Lab"
executable=HangarNative
swift_args=()
swift_debug=(-g)
build_mode=debug
cargo_mode=()
signer=-
bundle_id=dev.hangar.native.chromium
release=false
case "${1:-}" in
  --release|--candidate|--fixture|--distribution)
    app_name="Hangar"
    executable=Hangar
    release=true
    swift_debug=()
    build_mode=release
    cargo_mode=(--release)
    bundle_id=dev.hangar.mac
    if [[ "$1" == --fixture ]]; then
      bundle_id=dev.hangar.mac.fixture
      : "${HANGAR_NATIVE_APP_DIR:=$out/fixture}"
    fi
    if [[ "$1" == --release ]]; then signer="${HANGAR_SIGN_IDENTITY:-Hangar Local}"; fi
    if [[ "$1" == --distribution ]]; then
      signer="${HANGAR_SIGN_IDENTITY:-}"
      [[ "$signer" == "Developer ID Application: "* ]] || {
        echo 'Distribution requires HANGAR_SIGN_IDENTITY set to a Developer ID Application identity.' >&2; exit 1; }
    fi;;
  --chromium) app_name="Hangar Chromium Lab"; executable="$app_name";;
  "") ;;
  *) echo "Usage: native/build.sh [--chromium|--candidate|--fixture|--release|--distribution]" >&2; exit 2;;
esac
version=$(plutil -extract CFBundleShortVersionString raw mac/Info.plist)
build_number=$(plutil -extract CFBundleVersion raw mac/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build_number" =~ ^[1-9][0-9]*$ ]] || exit 2
distribution=false
if [[ "${1:-}" == --distribution ]]; then distribution=true; fi
sign_code() {
  local target="$1"
  local args=(--force --sign "$signer")
  if $distribution; then
    args+=(--options runtime --timestamp)
    if [[ -n "${2:-}" ]]; then args+=(--entitlements "$2"); fi
  fi
  codesign "${args[@]}" "$target"
}
source scripts/lock-build.sh
destination="${HANGAR_NATIVE_APP_DIR:-$out}/$app_name.app"
app="$destination"
if $release; then
  mkdir -p "$(dirname "$destination")"
  staging=$(mktemp -d "$(dirname "$destination")/.native-build.XXXXXX")
  trap 'rm -rf "$staging"' EXIT
  app="$staging/$app_name.app"
fi
resources="$app/Contents/Resources"
mkdir -p "$out/generated" "$app/Contents/MacOS" "$resources"
cargo build --locked --lib ${cargo_mode[@]+"${cargo_mode[@]}"}
cargo build --locked --bin bindgen --features bindings ${cargo_mode[@]+"${cargo_mode[@]}"}
"target/$build_mode/bindgen" generate "target/$build_mode/libhangar_core.dylib" --language swift \
  --out-dir "$out/generated" --no-format
cp mac/Info.plist "$app/Contents/Info.plist"
cp -R ../assets/icons "$resources/"
cp mac/Resources/* "$resources/"
cp ../config/connectors/registrations.json "$resources/"
node scripts/catalog.mjs "$resources/catalog.json"
if $release || [[ "${1:-}" == --chromium ]]; then source chromium/package.sh; fi
if $release; then
  swift_args+=(-D NATIVE_RELEASE)
  if [[ "$1" == --fixture ]]; then
    swift_args+=(-D HANGAR_FIXTURE acceptance/XVideoContract.swift)
    cp acceptance/public-page.js "$resources/public-page.js"
  fi
  cp ../LICENSE "$resources/Hangar-LICENSE.txt"
  python3 scripts/rust-notices.py "$resources"
  connector_helper="$app/Contents/Frameworks/Hangar WhatsApp Helper"
  helpers/whatsapp/build.sh "$connector_helper" "$resources"
  sign_code "$connector_helper"
  if [[ "${1:-}" != --candidate && "${1:-}" != --fixture ]]; then
    plutil -insert CFBundleURLTypes -json '[{"CFBundleURLName":"Hangar","CFBundleURLSchemes":["hangar","mailto"]}]' "$app/Contents/Info.plist"
  fi
  xcrun swiftc -O -parse-as-library -target arm64-apple-macos26 -module-cache-path "$out/module-cache" installer/Install.swift installer/ProfileRecovery.swift -o "$staging/hangar-install"
  sign_code "$staging/hangar-install"
  if [[ ! -s "$out/Hangar.icns" || ../scripts/make-icon.swift -nt "$out/Hangar.icns" || ../scripts/make-icon.sh -nt "$out/Hangar.icns" ]]; then
    ../scripts/make-icon.sh
  fi
  cp "$out/Hangar.icns" "$resources/Hangar.icns"
  plutil -insert CFBundleIconFile -string Hangar.icns "$app/Contents/Info.plist"
fi
xcrun swiftc -target arm64-apple-macos26 -parse-as-library -O ${swift_debug[@]+"${swift_debug[@]}"} \
  -module-cache-path "$out/module-cache" -I "$out/generated" \
  -Xcc "-fmodule-map-file=$out/generated/HangarCoreFFI.modulemap" \
  "$out/generated/HangarCore.swift" mac/Sources/*.swift "target/$build_mode/libhangar_core.a" \
  ${swift_args[@]+"${swift_args[@]}"} -o "$app/Contents/MacOS/$executable"
if $release; then python3 -B scripts/check-app.py "$app" "$1"; fi
sign_code "$app" mac/Hangar.entitlements
codesign --verify --deep --strict "$app"
if $release; then
  python3 -B scripts/publish-bundle.py "$app" "$destination"
  mv -f "$staging/hangar-install" "$(dirname "$destination")/hangar-install"
fi
echo "$destination"
