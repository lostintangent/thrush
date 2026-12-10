#!/usr/bin/env python3
"""Lets a hosted run build from the .build folder an earlier run left. A checkout gives every file a new time, so the
build would compile everything again. `record` notes each tracked file's contents and time in .build as a build leaves
it, and `restore`, after the folder comes back, gives each file whose contents haven't changed the time it had then, so
the build compiles only what changed. A file that's new or changed keeps the checkout's time.
  scripts/build-times.py record|restore"""
import os
from pathlib import Path
import subprocess
import sys

RECORD = Path(".build/source-times.tsv")


def tracked():
    """Each tracked file's path and the hash of its contents."""
    listing = subprocess.run(["git", "ls-files", "--stage", "-z"], capture_output=True, text=True, check=True).stdout
    for entry in filter(None, listing.split("\0")):
        info, path = entry.split("\t", 1)
        yield path, info.split()[1]


if sys.argv[1:] == ["record"]:
    RECORD.parent.mkdir(exist_ok=True)
    RECORD.write_text("".join(f"{path}\t{contents}\t{os.stat(path, follow_symlinks=False).st_mtime_ns}\n"
                              for path, contents in tracked() if os.path.lexists(path)))
elif sys.argv[1:] == ["restore"]:
    times = {}
    if RECORD.exists():
        for line in RECORD.read_text().splitlines():
            path, contents, time = line.split("\t")
            times[path] = contents, int(time)
    kept = changed = 0
    for path, contents in tracked():
        if times.get(path, (None,))[0] == contents:
            os.utime(path, ns=(times[path][1],) * 2, follow_symlinks=False)
            kept += 1
        else:
            changed += 1
    print(f"{kept} files kept their earlier time, and {changed} are new or changed.")
else:
    sys.exit(__doc__.splitlines()[-1].strip())
