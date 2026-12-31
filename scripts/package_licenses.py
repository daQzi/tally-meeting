#!/usr/bin/env python3
"""Check the reviewed inputs and assemble the offline license file for every distribution."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
REPO = "daQzi/tally-meeting"
INVENTORY = ROOT / "scripts/license_review.json"
PUBLIC = ("NOTICE", "COMMERCIAL_LICENSE.md", "LICENSE")
INPUTS = (
    "shared.lock.json",
    "apps/macos/Sources/TallyMeetingCore/LocalONNXModelCatalog.swift",
    "apps/windows/Services/LocalSpeechModel.cs",
    "apps/macos/Package.swift",
    "packages/tally-shared-apple/Package.swift",
    "apps/windows/TallyMeeting.csproj",
    "packages/tally-shared-windows/Tally.Shared.csproj",
    "Package.swift",
    "apps/windows/Community/Tally.Shared.csproj",
)


def digest(data):
    return hashlib.sha256(data.encode("utf-8")).hexdigest()


def read(path):
    return path.read_text(encoding="utf-8").replace("\r\n", "\n")


def review(root):
    # Exclude version stamps, app IDs and other build settings unrelated to dependencies.
    inputs = {}
    for relative in INPUTS:
        content = read(root / relative)
        if relative.endswith(("LocalONNXModelCatalog.swift", "LocalSpeechModel.cs")):
            content = "\n".join(line.strip() for line in content.splitlines()
                                if re.search(r'https?://|sherpa-onnx-|[0-9a-f]{64}', line))
        elif relative.endswith((".csproj", ".swift")):
            content = "\n".join(line.strip() for line in content.splitlines()
                                if re.search(r"PackageReference|ProjectReference|binaryTarget|\.package\(|"
                                             r"url:|checksum:", line))
        inputs[relative] = digest(content)
    files = {p.name: digest(read(p)) for p in sorted((root / "THIRD_PARTY_LICENSES").iterdir()) if p.is_file() and not p.name.startswith(".")}
    return {"dependencies": inputs, "notices": files}


def check(root, reviewed):
    actual = review(root)
    for group, entries in actual.items():
        before = reviewed[group]
        changed = [k for k in sorted(before.keys() | entries.keys()) if entries.get(k) != before.get(k)]
        if changed:
            raise ValueError(f"Review {group} before updating license_review.json: {', '.join(changed)}")
    if digest(read(root / "LICENSE")) != "0d96a4ff68ad6d4b6f1f30f713b18d5184912ba8dd389f86aa7710db079abcb0":
        raise ValueError("Expected the unmodified GNU AGPL version 3 text")
    for name in ("NOTICE", "COMMERCIAL_LICENSE.md", "README.md", "CONTRIBUTING.md"):
        if "AGPL-3.0-only" not in read(root / name):
            raise ValueError(f"Missing AGPL-3.0-only in {name}")
    if not (root / "CLA.md").is_file():
        raise ValueError("Missing contribution agreement")
    return actual["notices"]


def source_url():
    repo = os.environ.get("GITHUB_REPOSITORY", REPO)
    revision = os.environ.get("GITHUB_SHA", "")
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo) or (revision and not re.fullmatch(r"[0-9a-f]{40}", revision)):
        raise ValueError("Invalid source repository or revision")
    if os.environ.get("GITHUB_ACTIONS") == "true" and not revision:
        raise ValueError("CI distributions must identify their source revision")
    return f"https://github.com/{repo}" + (f"/tree/{revision}" if revision else "")


def bundle(root, names):
    parts = [source_url(), "Source code / 对应源码 · GNU AGPL-3.0-only · No warranty",
             "Commercial licensing / 单独商业授权 · https://tally.code1024.cc/"]
    # Model credits are also opened from the download panel.
    model = "MODEL_NOTICES.md"
    other = ("THIRD_PARTY_LICENSES/" + name for name in names if name != model)
    for file in ("THIRD_PARTY_LICENSES/" + model, *PUBLIC, *other):
        parts.append(f"===== {file} =====\n\n{read(root / file).rstrip()}")
    return "\n\n".join(parts) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--release-notes", type=Path, help="Print release notes with the source revision")
    mode.add_argument("--inventory", action="store_true", help="Print a proposed inventory for human review")
    mode.add_argument("--output", type=Path, help="Destination resource directory")
    mode.add_argument("--verify", type=Path, help="Check an unpacked resource directory")
    args = parser.parse_args()
    if args.inventory:
        print(json.dumps(review(ROOT), indent=2))
        return
    names = check(ROOT, json.loads(read(INVENTORY)))
    if args.release_notes:
        source = source_url()
        if not os.environ.get("GITHUB_SHA"):
            raise ValueError("Release notes require GITHUB_SHA")
        print("Source code / 对应源码 · AGPL-3.0-only")
        print(source)
        print()
        print(read(args.release_notes).rstrip())
        print()
        print("Commercial licensing / 商业授权")
        print(source.replace("/tree/", "/blob/", 1) + "/COMMERCIAL_LICENSE.md")
        return
    text = bundle(ROOT, names)
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
        (args.output / "Tally-Licenses.txt").write_bytes(text.encode("utf-8"))
    if args.verify and read(args.verify / "Tally-Licenses.txt") != text:
        raise ValueError("Stale or incomplete bundled license file")
    print(f"Verified {len(names)} third-party files for {REPO}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error))
