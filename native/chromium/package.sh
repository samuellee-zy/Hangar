#!/bin/bash
# Sourced by build.sh after the shared host resources and plist are in place.
cef_version=$(plutil -extract version raw chromium/cef.json)
cef_api=$(plutil -extract api raw chromium/cef.json)
cef_digest=$(plutil -extract sha256 raw chromium/cef.json)
case "$(plutil -extract channel raw chromium/cef.json)" in
  stable) cef_suffix='' ;;
  beta) cef_suffix='_beta' ;;
  *) echo "Unknown CEF distribution channel" >&2; exit 1 ;;
esac
archive="cef_binary_${cef_version}_macosarm64${cef_suffix}_minimal"
sdk="$out/cef-sdk/$cef_digest/$archive"
if [[ ! -d "$sdk/Release" ]]; then
  mkdir -p "$out/cef-sdk/$cef_digest"
  (
    stage=$(mktemp -d "$out/cef-sdk/.download.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    curl -fLsS --proto '=https' --proto-redir '=https' --retry 3 \
      "https://cef-builds.spotifycdn.com/$archive.tar.xz" -o "$stage/cef.tar.xz"
    echo "$cef_digest  $stage/cef.tar.xz" | shasum -a 256 -c -
    tar -xf "$stage/cef.tar.xz" -C "$stage"
    test -d "$stage/$archive/Release"
    mv "$stage/$archive" "$sdk"
  )
fi
wrapper_key=$( { xcrun clang++ --version; xcrun --show-sdk-version; shasum -a 256 chromium/build-wrapper.py chromium/cef.json; } | shasum -a 256 | cut -c1-16)
obj="$out/cef-wrapper/$cef_version-$wrapper_key"
python3 chromium/build-wrapper.py "$sdk" "$obj" "$cef_api"
echo "$obj" > "$out/cef-object-path"
flags=(-arch arm64 -mmacosx-version-min=26.0 -std=c++20 "-DCEF_API_VERSION=$cef_api" -DNDEBUG -fno-rtti -fobjc-arc -I "$sdk")
browser_object="$obj/Chromium.o"
if [[ "${1:-}" == --fixture ]]; then
  flags+=(-DHANGAR_FIXTURE)
  browser_object="$obj/ChromiumFixture.o"
fi
xcrun clang++ "${flags[@]}" -c chromium/Chromium.mm -o "$browser_object"
xcrun clang++ "${flags[@]}" -c chromium/Filters.mm -o "$obj/Filters.o"
node chromium/bundle-filters.mjs "$resources"
node chromium/bundle-filters.mjs "$resources" push
cp push/subscription.js "$resources/push-subscription.js"
node chromium/page-plan.mjs "$resources"
if $release; then
  gzip -dc chromium/resources/easylist.txt.gz > "$resources/blocking.txt"
  echo "216b762d385a368b3843c1e3dedd80e3c5cdf18e6adcbb667c3731b630ec29f0  $resources/blocking.txt" | shasum -a 256 -c -
else
  cp "${HANGAR_CEF_FILTERS:-chromium/blocking.txt}" "$resources/blocking.txt"
fi
xcrun clang++ "${flags[@]}" chromium/helper.mm "$obj/cef-wrapper.a" -framework Cocoa -o "$obj/helper"
frameworks="$app/Contents/Frameworks"
framework='Chromium Embedded Framework.framework'
mkdir -p "$frameworks" "$frameworks/$framework/Versions/A"
ditto "$sdk/Release/$framework" "$frameworks/$framework/Versions/A"
ln -sfn A "$frameworks/$framework/Versions/Current"
for item in 'Chromium Embedded Framework' Libraries Resources; do
  ln -sfn "Versions/Current/$item" "$frameworks/$framework/$item"
done
cp "$sdk/LICENSE.txt" "$resources/CEF-LICENSE.txt"
cp "$sdk/CREDITS.html" "$resources/CEF-CREDITS.html"
for library in "$frameworks/$framework/Versions/A/Libraries/"*.dylib; do sign_code "$library"; done
sign_code "$frameworks/$framework"
for kind in '' Alerts GPU Plugin Renderer; do
  suffix=''
  subid=''
  if [[ -n "$kind" ]]; then suffix=" ($kind)"; subid=".$(echo "$kind" | tr A-Z a-z)"; fi
  name="$executable Helper$suffix"
  helper="$frameworks/$name.app/Contents"
  mkdir -p "$helper/MacOS"
  cp "$obj/helper" "$helper/MacOS/$name"
  python3 - "$helper/Info.plist" "$name" "$bundle_id.helper$subid" "$build_number" "$version" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as f:
    plistlib.dump(dict(CFBundleIdentifier=sys.argv[3], CFBundleExecutable=sys.argv[2],
                       CFBundleName=sys.argv[2], CFBundlePackageType='APPL', CFBundleVersion=sys.argv[4], CFBundleShortVersionString=sys.argv[5], LSUIElement=True),f)
PY
  if [[ "$kind" == Renderer ]]; then
    sign_code "$frameworks/$name.app" mac/Renderer.entitlements
  else
    sign_code "$frameworks/$name.app"
  fi
done
plist="$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$bundle_id" "$plist"
plutil -replace CFBundleName -string "$executable" "$plist"
plutil -replace CFBundleExecutable -string "$executable" "$plist"
plutil -replace NSPrincipalClass -string HGApplication "$plist"
swift_args=(-D CEF_COMPARISON -import-objc-header chromium/Chromium.h chromium/ChromiumPane.swift chromium/SleepingEndpoints.swift "$browser_object" "$obj/Filters.o" "$obj/cef-wrapper.a" -lc++ -framework AVFoundation -framework JavaScriptCore)
swift_args+=(push/*.swift)
