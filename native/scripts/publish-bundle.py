"""Replace a local macOS build output without merging it with an older bundle."""
import ctypes
import os
from pathlib import Path
import sys


def publish(source, target):
    if source.is_symlink() or not source.is_dir():
        raise ValueError("Expected a staged bundle directory")
    if not os.path.lexists(target):
        source.rename(target)
        return
    if target.is_symlink() or not target.is_dir() or target.samefile(source):
        raise ValueError("Expected a separate build output directory")
    # macOS can exchange nonempty directories atomically. The previous bundle
    # stays in the caller's temporary directory for its normal exit cleanup.
    swap = ctypes.CDLL(None, use_errno=True).renamex_np
    if swap(os.fsencode(source), os.fsencode(target), 2) != 0:  # RENAME_SWAP in sys/attr.h
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


if __name__ == "__main__":
    staged, destination = map(Path, sys.argv[1:])
    publish(staged, destination)
