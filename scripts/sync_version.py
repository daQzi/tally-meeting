#!/usr/bin/env python3
"""Synchronize or verify the Tally Meeting release version across both desktop client targets."""

from __future__ import annotations

import argparse
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CLI_VERSIONS = {
    "apps/macos/Sources/TallyMeetingCore/MeetingCLIAndMCPCore.swift": 'public static let cliVersion = "',
    "apps/windows/Services/LocalMcpServer.cs": 'public const string Version = "',
}

SEMVER_RE = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z.-]+))?$")


def parse_semver(raw: str) -> tuple[str, int, int, int]:
    ver = raw.strip()
    if ver.startswith(("v", "V")):
        ver = ver[1:]
    match = SEMVER_RE.match(ver)
    if not match:
        raise ValueError(f"Invalid semantic version '{raw}'; expected e.g. 1.1.0 or 1.1.0-beta.1")
    major, minor, patch = int(match.group(1)), int(match.group(2)), int(match.group(3))
    return ver, major, minor, patch


def replace_exact_count(path: Path, pattern: re.Pattern[str], repl: str, expected_count: int, label: str) -> bool:
    text = path.read_text(encoding="utf-8")
    new_text, count = pattern.subn(repl, text)
    if count != expected_count:
        raise RuntimeError(f"{label} in {path}: expected {expected_count} match(es), found {count}")
    if new_text != text:
        path.write_text(new_text, encoding="utf-8")
        return True
    return False


def update_plist_version(path: Path, version: str, build: int) -> None:
    text = path.read_text(encoding="utf-8")
    text = re.sub(
        r"(<key>CFBundleShortVersionString</key>\s*<string>)[^<]*(</string>)",
        rf"\g<1>{version}\g<2>",
        text,
        count=1,
    )
    text = re.sub(
        r"(<key>CFBundleVersion</key>\s*<string>)[^<]*(</string>)",
        rf"\g<1>{build}\g<2>",
        text,
        count=1,
    )
    path.write_text(text, encoding="utf-8")


def apply_version(version: str, major: int, minor: int, patch: int, build: int) -> None:
    update_plist_version(ROOT / "apps/macos/Resources/Info.plist", version, build)
    for path, prefix in CLI_VERSIONS.items():
        replace_exact_count(ROOT / path, re.compile(re.escape(prefix) + '[^"]+"'),
                            f'{prefix}{version}"', 1, "CLI version")
    for csproj_rel in (
        "apps/windows/TallyMeeting.csproj",
    ):
        csproj = ROOT / csproj_rel
        replace_exact_count(
            csproj,
            re.compile(r"(<Version>)[^<]+(</Version>)"),
            rf"\g<1>{version}\g<2>",
            1,
            "<Version>",
        )
        replace_exact_count(
            csproj,
            re.compile(r"(<FileVersion>)[^<]+(</FileVersion>)"),
            rf"\g<1>{major}.{minor}.{patch}.{build}\g<2>",
            1,
            "<FileVersion>",
        )
        replace_exact_count(
            csproj,
            re.compile(r"(<AssemblyVersion>)[^<]+(</AssemblyVersion>)"),
            rf"\g<1>{major}.{minor}.{patch}.0\g<2>",
            1,
            "<AssemblyVersion>",
        )

    for iss_rel in (
        "apps/windows/installer/TallyMeeting.iss",
    ):
        iss = ROOT / iss_rel
        replace_exact_count(
            iss,
            re.compile(r'(#define\s+MyAppVersion\s+")[^"]+(")'),
            rf"\g<1>{version}\g<2>",
            1,
            "MyAppVersion",
        )

def check_versions() -> list[str]:
    errors: list[str] = []

    with (ROOT / "apps/macos/Resources/Info.plist").open("rb") as f:
        mac_plist = plistlib.load(f)
    version = str(mac_plist.get("CFBundleShortVersionString", "")).strip()
    build = str(mac_plist.get("CFBundleVersion", "")).strip()

    try:
        norm_ver, major, minor, patch = parse_semver(version)
        if norm_ver != version:
            errors.append(f"macOS Info.plist version '{version}' is not canonical (expected '{norm_ver}')")
    except ValueError as exc:
        errors.append(f"macOS Info.plist: {exc}")
        return errors

    if not build.isdigit():
        errors.append(f"macOS Info.plist CFBundleVersion '{build}' is not numeric")
        return errors

    expected_file_ver = f"{major}.{minor}.{patch}.{build}"
    for path, prefix in CLI_VERSIONS.items():
        if f'{prefix}{version}"' not in (ROOT / path).read_text(encoding="utf-8"):
            errors.append(f"{path} CLI version mismatch (expected {version})")
    for csproj_rel in (
        "apps/windows/TallyMeeting.csproj",
    ):
        csproj = (ROOT / csproj_rel).read_text(encoding="utf-8")
        if f"<Version>{version}</Version>" not in csproj:
            errors.append(f"{csproj_rel} <Version> mismatch (expected {version})")
        if f"<FileVersion>{expected_file_ver}</FileVersion>" not in csproj:
            errors.append(f"{csproj_rel} <FileVersion> mismatch (expected {expected_file_ver})")
        if f"<AssemblyVersion>{major}.{minor}.{patch}.0</AssemblyVersion>" not in csproj:
            errors.append(f"{csproj_rel} <AssemblyVersion> mismatch")

    for iss_rel in (
        "apps/windows/installer/TallyMeeting.iss",
    ):
        iss = (ROOT / iss_rel).read_text(encoding="utf-8")
        if f'#define MyAppVersion "{version}"' not in iss:
            errors.append(f"{iss_rel} MyAppVersion mismatch (expected {version})")

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--set", dest="set_version", help="Set semantic version across all platforms (e.g. 1.1.0-beta.1)")
    parser.add_argument("--build", type=int, help="Numeric build / versionCode integer (e.g. 10101)")
    parser.add_argument("--check", action="store_true", help="Verify all platforms share the exact same version & build")
    args = parser.parse_args()

    if args.set_version:
        if args.build is None or args.build <= 0:
            parser.error("--set requires a positive integer --build")
        version, major, minor, patch = parse_semver(args.set_version)
        apply_version(version, major, minor, patch, args.build)
        print(f"[sync_version] Updated both desktop platforms to {version} (build={args.build}).")

    if args.check or not args.set_version:
        errors = check_versions()
        if errors:
            for err in errors:
                print(f"[sync_version] ERROR: {err}", file=sys.stderr)
            return 1
        with (ROOT / "apps/macos/Resources/Info.plist").open("rb") as f:
            mac_plist = plistlib.load(f)
        print(
            f"[sync_version] PASS: both desktop platforms synced at "
            f"{mac_plist['CFBundleShortVersionString']} (build={mac_plist['CFBundleVersion']})."
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
