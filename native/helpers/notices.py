"""Collect the licensing notices for modules incorporated into the helper."""
import shutil
import sys
from pathlib import Path

output, toolchain = map(Path, sys.argv[1:])
modules = [("Go", toolchain)]
for line in sys.stdin:
    words = line.strip().split(" ", 1)
    if len(words) == 2 and not words[0].startswith("dev.hangar/"):
        modules.append((words[0], Path(words[1])))
for module, source in modules:
    folder = output / "licenses" / module
    folder.mkdir(parents=True, exist_ok=True)
    for file in source.iterdir():
        if file.is_file() and file.name.upper().startswith(("LICEN", "COPYING", "NOTICE", "PATENTS")):
            shutil.copy2(file, folder / file.name)
