#!/bin/bash
# Requires rustup, Xcode command-line tools and npm ci at repository root.
set -euo pipefail
cd "$(dirname "$0")"
tools="$PWD/.build/toolchain"
mkdir -p "$tools"
if [[ -x "$tools/cargo/bin/cargo" ]]; then
  # Cargo's template macros resolve includes relative to the physical registry path.
  export CARGO_HOME="$(cd "$tools/cargo" && pwd -P)"
  export RUSTUP_HOME="$(cd "$tools/rustup" && pwd -P)"
  export PATH="$CARGO_HOME/bin:$PATH"
fi
cargo fetch --locked
version=$(awk '$1 == "go" {print $2}' helpers/whatsapp/go.mod)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
archive="go$version.darwin-arm64.tar.gz"
goroot="$tools/go$version"
if [[ ! -f "$tools/$archive" ]]; then
  curl -fLsS --retry 3 "https://go.dev/dl/$archive" -o "$tools/$archive.tmp"
  mv "$tools/$archive.tmp" "$tools/$archive"
fi
echo "fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0  $tools/$archive" | shasum -a 256 -c -
if [[ ! -d "$goroot" ]]; then
  stage=$(mktemp -d "$tools/.go.XXXXXX")
  trap 'rm -rf "$stage"' EXIT
  tar -xzf "$tools/$archive" -C "$stage"
  mv "$stage/go" "$goroot"
fi
cd helpers/whatsapp
export GOENV=off GOTOOLCHAIN=local GOPATH="$tools/gopath" GOCACHE="$tools/../go-cache"
[[ "$("$goroot/bin/go" version)" == "go version go$version darwin/arm64" ]] || exit 1
"$goroot/bin/go" mod download
"$goroot/bin/go" mod verify
