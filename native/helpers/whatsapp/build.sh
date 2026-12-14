#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
out="$root/.build"
go="$out/toolchain/go/bin/go"
[[ -x "$go" && "$("$go" version)" == 'go version go1.27.4 darwin/arm64' ]] || { echo 'The pinned Go 1.27.4 arm64 toolchain is required in native/.build/toolchain/go.' >&2; exit 1; }
export GOENV=off GOTOOLCHAIN=local GOPATH="$out/toolchain/gopath" GOCACHE="$out/go-cache" CGO_ENABLED=1
export MACOSX_DEPLOYMENT_TARGET=26.0
sqlmod=$("$go" list -m -f '{{.Dir}}' github.com/mattn/go-sqlite3)
cipher=("$root"/target/release/build/libsqlite3-sys-*/out/libsqlcipher.a)
crypto=("$root"/target/release/build/openssl-sys-*/out/openssl-build/install/lib/libcrypto.a)
headers=("${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/libsqlite3-sys-0.35.0/sqlcipher/sqlite3.h)
driver="$out/whatsapp-driver/v1.14.53"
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
export CGO_CFLAGS="-mmacosx-version-min=26.0 -I$(dirname "${headers[0]}")"
export CGO_LDFLAGS="-mmacosx-version-min=26.0 ${cipher[0]} ${crypto[0]} -framework Security -framework CoreFoundation"
if [[ "$1" == --test ]]; then
  "$go" test -count=1 -mod=readonly -modfile "$mod" -tags libsqlite3 -v .
  exit
fi
"$go" build -mod=readonly -modfile "$mod" -trimpath -tags libsqlite3 -ldflags '-s -w' -o "$1" .
if otool -L "$1" | tail -n +2 | grep -E '/opt/homebrew|/usr/local|libsqlite3'; then
  echo 'The helper linked an unexpected runtime library.' >&2; exit 1
fi
if [[ -n "${2:-}" ]]; then
  "$go" list -deps -tags libsqlite3 -f '{{with .Module}}{{.Path}} {{.Dir}}{{end}}' . | sort -u | python3 ../notices.py "$2" "$out/toolchain/go"
fi
