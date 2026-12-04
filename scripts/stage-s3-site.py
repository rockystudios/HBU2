#!/usr/bin/env python3
"""Copy tracked public website files into an empty deployment directory."""

import shutil
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
destination = Path(sys.argv[1]).resolve()
if not destination.is_dir() or any(destination.iterdir()):
    raise SystemExit("Deployment destination must be an existing empty directory.")

public_dirs = {"apps", "assets", "club", "downloads", "games", "geo", "insta", "js", "resources"}
tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).split(b"\0")
for entry in tracked:
    if not entry:
        continue
    path = Path(entry.decode("utf-8"))
    if any(part.startswith(".") for part in path.parts):
        continue
    public = (len(path.parts) == 1 and path.suffix == ".html") or path.parts[0] in public_dirs or path.parts[:2] == ("proxy", "public")
    if not public:
        continue
    source = root / path
    if source.is_symlink() or not source.is_file():
        raise SystemExit(f"Tracked public file is missing or not a regular file: {path}")
    target = destination / path
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)
