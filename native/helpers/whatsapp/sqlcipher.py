"""Resolve the exact headers and libraries that Cargo selected for this Mac build."""
import json
from pathlib import Path
import sys


def selected_paths(messages):
    candidates = {"libsqlcipher.a": set(), "libcrypto.a": set(), "sqlite3.h": set()}
    for message in messages:
        package = message.get("package_id", "").split("#")[-1].split("@")[0]
        if message["reason"] == "compiler-artifact" and package == "sqlcipher-src":
            directory = Path(message["manifest_path"]).parent / "sqlcipher"
            candidates["sqlite3.h"].add(directory / "sqlite3.h")
        if message["reason"] == "build-script-executed":
            library = {"libsqlite3-sys": "sqlcipher", "openssl-sys": "crypto"}.get(package)
            if library and "static=" + library in message["linked_libs"]:
                name = "lib" + library + ".a"
                for directory in message["linked_paths"]:
                    path = Path(directory.removeprefix("native=")) / name
                    if path.is_file():
                        candidates[name].add(path)
    for name, paths in candidates.items():
        if len(paths) != 1 or not next(iter(paths)).is_file():
            raise SystemExit(f"Expected exactly one active Cargo artifact for {name}")
    return [next(iter(paths)) for paths in candidates.values()]


if __name__ == "__main__":
    cipher, crypto, header = selected_paths(map(json.loads, sys.stdin))
    print(cipher, crypto, header.parent, sep="\t")
