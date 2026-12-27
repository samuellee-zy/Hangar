"""Build the pinned CEF distribution's C++ wrapper with the Apple command-line tools."""
import concurrent.futures
import os
from pathlib import Path
import re
import subprocess
import sys

sdk, output = map(lambda p: Path(p).resolve(), sys.argv[1:3])
api = int(sys.argv[3])
source_dir = sdk / "libcef_dll"
output.mkdir(parents=True, exist_ok=True)
manifest = (source_dir / "CMakeLists.txt").read_text()
sources = []
for name, body in re.findall(r"set\((LIBCEF_\w*SRCS(?:_\w+)?)\s+([^)]*)\)", manifest):
    if name.endswith(("_WINDOWS", "_LINUX")):
        continue
    sources.extend(source_dir / p for p in body.split() if p.endswith((".cc", ".mm")))
# Calling the compiler by absolute path skips xcrun's SDK selection. A clean
# runner may have no SDKROOT and no libc++ headers outside the macOS SDK.
compiler = subprocess.check_output(["xcrun", "--sdk", "macosx", "--find", "clang++"], text=True).strip()
sysroot = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()


def compile_unit(source):
    obj = output / (source.stem + ".o")
    if not obj.exists() or obj.stat().st_mtime < source.stat().st_mtime:
        subprocess.run([compiler, "-isysroot", sysroot, "-arch", "arm64", "-mmacosx-version-min=26.0", "-std=c++20",
                        "-DNDEBUG", "-DWRAPPING_CEF_SHARED", f"-DCEF_API_VERSION={api}",
                        "-fno-exceptions", "-fno-rtti", "-O1", "-I", str(sdk), "-c", str(source), "-o", str(obj)], check=True)
    return obj

with concurrent.futures.ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 1)) as pool:
    objects = list(pool.map(compile_unit, sources))
subprocess.run(["xcrun", "libtool", "-static", "-o", output / "cef-wrapper.a", *objects], check=True)
