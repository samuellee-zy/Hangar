#!/bin/bash
# Sourced by build.sh after the shared host resources and plist are in place.
cef_version='158.0.3+g8c29be2+chromium-158.0.8127.18'
archive="cef_binary_${cef_version}_macosarm64_minimal"
sdk="$out/cef-sdk/$archive"
if [[ ! -d "$sdk/Release" ]]; then
  mkdir -p "$out/cef-sdk"
  curl -fLsS "https://cef-builds.spotifycdn.com/$archive.tar.bz2" -o "$out/cef-sdk/cef.tar.bz2"
  echo "eb4877f894615c0f1b806b699c74d19c476696f7716daee22811b883a9e8441f  $out/cef-sdk/cef.tar.bz2" | shasum -a 256 -c -
  tar -xjf "$out/cef-sdk/cef.tar.bz2" -C "$out/cef-sdk"
fi
wrapper_key=$( { xcrun clang++ --version; xcrun --show-sdk-version; shasum -a 256 chromium/build-wrapper.py; } | shasum -a 256 | cut -c1-16)
obj="$out/cef-wrapper/$cef_version-$wrapper_key"
python3 chromium/build-wrapper.py "$sdk" "$obj"
echo "$obj" > "$out/cef-object-path"
flags=(-arch arm64 -mmacosx-version-min=26.0 -std=c++20 -DCEF_API_VERSION=15800 -DNDEBUG -fno-rtti -fobjc-arc -I "$sdk")
xcrun clang++ "${flags[@]}" -c chromium/Chromium.mm -o "$obj/Chromium.o"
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
swift_args=(-D CEF_COMPARISON -import-objc-header chromium/Chromium.h chromium/ChromiumPane.swift chromium/SleepingEndpoints.swift "$obj/Chromium.o" "$obj/Filters.o" "$obj/cef-wrapper.a" -lc++ -framework AVFoundation -framework JavaScriptCore)
swift_args+=(push/*.swift)
