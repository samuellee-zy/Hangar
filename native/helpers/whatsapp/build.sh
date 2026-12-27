#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
out="$root/.build"
export GOENV=off GOTOOLCHAIN=local GOPATH="$out/toolchain/gopath" GOCACHE="$out/go-cache" CGO_ENABLED=1
export MACOSX_DEPLOYMENT_TARGET=26.0
version=$(awk '$1 == "go" {print $2}' go.mod)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
goroot="$out/toolchain/go$version"
go="$goroot/bin/go"
[[ -x "$go" && "$("$go" version)" == "go version go$version darwin/arm64" ]] || {
  echo "Run native/bootstrap.sh to install Go $version for Apple Silicon." >&2; exit 1; }
if [[ -x "$out/toolchain/cargo/bin/cargo" ]]; then
  export CARGO_HOME="$(cd "$out/toolchain/cargo" && pwd -P)"
  export RUSTUP_HOME="$(cd "$out/toolchain/rustup" && pwd -P)"
  export PATH="$CARGO_HOME/bin:$PATH"
fi
sqlmod=$("$go" list -m -f '{{.Dir}}' github.com/mattn/go-sqlite3)
driver="$out/whatsapp-driver/$("$go" list -m -f '{{.Version}}' github.com/mattn/go-sqlite3)"
# Old release trees can contain ABI-incompatible archives. Use Cargo's
# current build messages, including the selected sqlcipher-src header.
libraries=$(cargo build --locked --release --lib --message-format=json-render-diagnostics | python3 -B sqlcipher.py)
IFS=$'\t' read -r cipher crypto headers <<< "$libraries"
mkdir -p "$driver"
if [[ ! -f "$driver/go.mod" ]]; then cp -R "$sqlmod/." "$driver"; fi
chmod u+w "$driver/sqlite3_libsqlite3.go"
# The upstream system-SQLite build tag links Homebrew SQLite on arm64. Keep its driver code
# and select exactly the SQLCipher archive already built for Hangar.
cat > "$driver/sqlite3_libsqlite3.go" <<'EOF'
//go:build libsqlite3

package sqlite3

/*
#cgo CFLAGS: -DUSE_LIBSQLITE3
*/
import "C"
EOF
mod="$out/whatsapp-driver/build.mod"
cp go.mod "$mod"
cp go.sum "$out/whatsapp-driver/build.sum"
"$go" mod edit -modfile "$mod" -replace "github.com/mattn/go-sqlite3=$driver"
export CGO_CFLAGS="-mmacosx-version-min=26.0 \"-I$headers\""
export CGO_LDFLAGS="-mmacosx-version-min=26.0 \"$cipher\" \"$crypto\" -framework Security -framework CoreFoundation"
if [[ "$1" == --test ]]; then
  "$go" test -count=1 -mod=readonly -modfile "$mod" -tags libsqlite3 -v .
  exit
fi
"$go" build -mod=readonly -modfile "$mod" -trimpath -tags libsqlite3 -ldflags '-s -w' -o "$1" .
if otool -L "$1" | tail -n +2 | grep -E '/opt/homebrew|/usr/local|libsqlite3'; then
  echo 'The helper linked an unexpected runtime library.' >&2; exit 1
fi
if [[ -n "${2:-}" ]]; then
  "$go" list -deps -tags libsqlite3 -f '{{with .Module}}{{.Path}} {{.Dir}}{{end}}' . | sort -u | python3 ../notices.py "$2" "$goroot"
fi
