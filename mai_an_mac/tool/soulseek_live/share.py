"""Snapshot only audio inside the folder explicitly selected on this Mac."""

import os
from pathlib import Path
import stat

AUDIO = {".mp3", ".flac", ".m4a", ".wav", ".ogg", ".opus", ".aac"}
MAX_BYTES = 2 * 1024**3
MAX_FILES = 2500


def stage_audio(source, destination, identity):
    destination.mkdir()
    fd = os.open(source, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        if not os.path.samestat(os.fstat(fd), identity):
            raise ValueError("The selected Mac folder changed. Choose it again.")
        return _copy_audio(fd, destination)
    finally:
        os.close(fd)


def _copy_audio(root_fd, destination):
    count = total = 0
    for folder, dirs, names, fd in os.fwalk(".", dir_fd=root_fd, follow_symlinks=False):
        dirs[:] = [d for d in dirs if not d.startswith(".") and "\\" not in d]
        relative = Path(folder)
        for name in names:
            if name.startswith(".") or "\\" in name or Path(name).suffix.lower() not in AUDIO:
                continue
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
            if not stat.S_ISREG(info.st_mode) or info.st_size == 0:
                continue
            # Anchor the open to the enumerated directory, even if a parent
            # is replaced between enumeration and copying.
            flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
            with os.fdopen(os.open(name, flags, dir_fd=fd), "rb") as src:
                opened = os.fstat(src.fileno())
                if not stat.S_ISREG(opened.st_mode) or not os.path.samestat(opened, info):
                    raise ValueError("The selected folder changed. Start the session again.")
                count += 1
                total += opened.st_size
                if count > MAX_FILES or total > MAX_BYTES:
                    raise ValueError("Select up to 2,500 audio files totalling 2 GB.")
                target = destination / relative / name
                target.parent.mkdir(parents=True, exist_ok=True)
                with target.open("xb") as out:
                    left = opened.st_size
                    while left:
                        data = src.read(min(1024**2, left))
                        if not data:
                            raise ValueError("A selected file changed. Start the session again.")
                        out.write(data)
                        left -= len(data)
    if not count:
        raise ValueError("The selected folder contains no shareable audio.")
    return count
