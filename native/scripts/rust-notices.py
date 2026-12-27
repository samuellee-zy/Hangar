"""Collect the locked production graph and copyright notices from Cargo's package sources."""
import json
import shutil
import subprocess
import sys
from pathlib import Path

destination = Path(sys.argv[1]) / "licenses" / "rust"
destination.mkdir(parents=True, exist_ok=True)
metadata = json.loads(subprocess.check_output(["cargo", "metadata", "--locked", "--offline", "--format-version=1"]))
nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
root = next(p["id"] for p in metadata["packages"] if p["name"] == "hangar-core")
stack, visited = [root], set()
while stack:
    name = stack.pop()
    if name in visited:
        continue
    visited.add(name)
    stack.extend(edge["pkg"] for edge in nodes[name]["deps"] if any(kind["kind"] != "dev" for kind in edge["dep_kinds"]))
manifest = []
for pkg in metadata["packages"]:
    if pkg["id"] not in visited or not pkg["source"]:
        continue
    directory = Path(pkg["manifest_path"]).parent
    name = pkg["name"] + "-" + pkg["version"]
    files = [p for p in directory.iterdir() if p.is_file() and p.name.upper().startswith(("LICENSE", "COPYING", "NOTICE", "COPYRIGHT"))]
    # SQLCipher and OpenSSL ship through separate source subdirectories inside their Rust crates.
    if pkg["name"] in ("libsqlite3-sys","openssl-src"):
        files.extend(p for p in directory.rglob("*") if p.is_file() and p.name in ("LICENSE", "LICENSE.txt", "LICENSE.md", "COPYING"))
    if pkg["name"] == "sqlcipher-src":
        files.extend((directory / "sqlcipher").glob("LICENSE-*"))
    for path in files:
        target = destination / name / path.relative_to(directory)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path,target)
    manifest.append(dict(name=pkg["name"], version=pkg["version"], license=pkg["license"], repository=pkg["repository"]))
(destination / "dependencies.json").write_text(json.dumps(manifest, indent=2) + "\n")
