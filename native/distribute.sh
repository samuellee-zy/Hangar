#!/bin/bash
# Build local distribution artifacts only. Publishing is a separate release decision.
set -euo pipefail
cd "$(dirname "$0")"
: "${HANGAR_NOTARY_PROFILE:?Set the notarytool Keychain profile name}"
: "${HANGAR_SIGN_IDENTITY:?Set the full Developer ID Application identity}"
version=$(plutil -extract CFBundleShortVersionString raw mac/Info.plist)
dest="$PWD/.build/distribution/$version"
export HANGAR_NATIVE_APP_DIR="$dest/payload"
./build.sh --distribution
cd "$dest"
app=payload/Hangar.app
installer=payload/hangar-install
codesign --verify --deep --strict "$app"
codesign --verify --strict "$installer"
codesign -dvvv "$app" 2>&1 | grep -F "Authority=$HANGAR_SIGN_IDENTITY"
codesign -dvvv "$app" 2>&1 | grep '^Timestamp='
ditto -c -k --sequesterRsrc payload submission.zip
xcrun notarytool submit submission.zip --keychain-profile "$HANGAR_NOTARY_PROFILE" --wait --output-format plist > receipt.plist
[[ "$(plutil -extract status raw receipt.plist)" == Accepted ]] || { echo 'Apple did not accept this submission.' >&2; exit 1; }
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute -vv "$app"
spctl --assess --type execute -vv "$installer"
archive="Hangar-$version-arm64.zip"
ditto -c -k --sequesterRsrc payload "$archive"
shasum -a 256 "$archive" > "$archive.sha256"
shasum -a 256 -c "$archive.sha256"
checksum=$(cut -d ' ' -f1 "$archive.sha256")
cat > hangar.rb <<RUBY
cask "hangar" do
  version "$version"
  sha256 "$checksum"

  url "https://github.com/samuellee-zy/Hangar/releases/download/v#{version}/Hangar-#{version}-arm64.zip"
  name "Hangar"
  desc "Workspace for web apps with separate account sessions"
  homepage "https://github.com/samuellee-zy/Hangar/"

  depends_on arch: :arm64
  depends_on macos: ">= :tahoe"

  app "Hangar.app"
end
RUBY
ruby -c hangar.rb
echo "Review $dest before publishing. The archive and cask are local."
