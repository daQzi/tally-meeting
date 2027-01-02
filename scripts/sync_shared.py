#!/usr/bin/env python3
"""Pin Tally desktop sources from a local Remote clone. Normal builds are offline."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
LOCK = ROOT / "shared.lock.json"
PATHS = ["packages/tally-shared-apple", "packages/tally-shared-windows",
         "shared/brand/brushed-reel.tokens.json", "shared/brand/Tally.png"]


def files():
    paths = subprocess.check_output(["git", "ls-files", "--cached", "--others",
                                     "--exclude-standard", "--", *PATHS], cwd=ROOT, text=True)
    return {p: (ROOT / p).read_bytes() for p in paths.splitlines()}


def hashes(sources):
    return {p: hashlib.sha256(data).hexdigest() for p, data in sorted(sources.items())}


def update(source, revision, old):
    def git(*args):
        return subprocess.check_output(["git", "-C", str(source), *args])

    commit = git("rev-parse", "--verify", "--end-of-options", revision + "^{commit}").decode().strip()
    entries = git("ls-tree", "-r", commit, "--", *PATHS).decode().splitlines()
    new = {}
    for entry in entries:
        header, name = entry.split("\t", 1)
        mode, kind, oid = header.split()
        if kind != "blob" or mode not in {"100644", "100755"}:
            raise ValueError(f"Unexpected type: {name}")
        new[name] = git("cat-file", "blob", oid)
    if not all(any(p == key or p.startswith(key + "/") for p in new) for key in PATHS):
        raise ValueError("Missing shared packages or assets")
    lock = {"source": "daQzi/tally-remote", "commit": commit, "files": hashes(new)}
    changed = sorted(p for p in old.keys() | new.keys() if old.get(p) != new.get(p))
    with TemporaryDirectory(dir=ROOT) as tmp:
        stage = Path(tmp)
        for name in changed:
            if name in new:
                (stage / name).parent.mkdir(parents=True, exist_ok=True)
                (stage / name).write_bytes(new[name])
        (stage / LOCK.name).write_text(json.dumps(lock, indent=2) + "\n", encoding="utf-8")
        try:
            for name in changed:
                print("Update" if name in new else "Remove", name)
                dst = ROOT / name
                if name in new:
                    dst.parent.mkdir(parents=True, exist_ok=True)
                    os.replace(stage / name, dst)
                else:
                    dst.unlink()
            os.replace(stage / LOCK.name, LOCK)
        except BaseException:
            for name in changed:
                if name in old:
                    (ROOT / name).write_bytes(old[name])
                else:
                    (ROOT / name).unlink(missing_ok=True)
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--update", nargs=2, metavar=("REMOTE_REPO", "REVISION"))
    args = parser.parse_args()
    current = files()
    if json.loads(LOCK.read_text(encoding="utf-8"))["files"] != hashes(current):
        parser.error("Shared files differ from shared.lock.json; review local edits first")
    if args.update:
        update(*args.update, current)
    print("Shared desktop sources match the lock file.")


if __name__ == "__main__":
    main()
