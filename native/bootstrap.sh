#!/bin/bash
# Requires rustup, Xcode command-line tools and npm ci at repository root.
set -euo pipefail
cd "$(dirname "$0")"
tools="$PWD/.build/toolchain"
mkdir -p "$tools"
if [[ -x "$tools/cargo/bin/cargo" ]]; then
  export CARGO_HOME="$tools/cargo" RUSTUP_HOME="$tools/rustup" PATH="$tools/cargo/bin:$PATH"
fi
cargo fetch --locked
archive=go1.27.4.darwin-arm64.tar.gz
if [[ ! -f "$tools/$archive" ]]; then
  curl -fLsS --retry 3 "https://go.dev/dl/$archive" -o "$tools/$archive.tmp"
  mv "$tools/$archive.tmp" "$tools/$archive"
fi
echo "91a44a2b8a716600ad94a4f143e156116620db8828086a6e3602291be9bd0bb4  $tools/$archive" | shasum -a 256 -c -
if [[ ! -x "$tools/go/bin/go" ]]; then tar -xzf "$tools/$archive" -C "$tools"; fi
cd helpers/whatsapp
export GOENV=off GOTOOLCHAIN=local GOPATH="$tools/gopath" GOCACHE="$tools/../go-cache"
"$tools/go/bin/go" mod download
"$tools/go/bin/go" mod verify
