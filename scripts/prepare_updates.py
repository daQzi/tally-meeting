"""Sign the Meeting archives and generate the tag-specific desktop update feeds."""

import argparse
import base64
import datetime
import email.utils
import json
import os
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RELEASES = "https://github.com/daQzi/tally-meeting/releases"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
BUNDLE = "Tally Meeting.app/Contents/"


def version_key(raw: str) -> tuple:
    match = re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*))?", raw)
    if not match:
        raise ValueError("Invalid Meeting version")
    preview = match[4].split(".") if match[4] else []
    if any(p.isdigit() and p.startswith("0") and len(p) > 1 for p in preview):
        raise ValueError("Invalid prerelease identifier")
    return (*map(int, match.groups()[:3]), not preview,
            tuple((0, int(p)) if p.isdigit() else (1, p) for p in preview))


def validate_policy(policy: dict, version: str) -> None:
    candidate = version_key(version)
    if not isinstance(policy, dict) or policy.keys() - {"stable", "beta"}:
        raise ValueError("Invalid Meeting update channel")
    for channel, floors in policy.items():
        if not isinstance(floors, dict) or floors.keys() - {"macos", "windows"}:
            raise ValueError("Invalid Meeting platform")
        for floor in floors.values():
            if not isinstance(floor, str) or version_key(floor) > candidate or (channel == "stable" and "-" in floor):
                raise ValueError("Minimum version must be installable on the selected channel")


def sign(archive: Path, seed: bytes, public: bytes) -> str:
    # RFC 8410 PKCS#8 and SubjectPublicKeyInfo wrappers. The seed only crosses stdin.
    private_der = bytes.fromhex("302e020100300506032b657004220420") + seed
    public_der = bytes.fromhex("302a300506032b6570032100") + public
    command = ["openssl", "pkeyutl", "-rawin", "-inkey", "/dev/stdin", "-keyform", "DER", "-in", str(archive)]
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "signature"
        subprocess.run([*command, "-sign", "-out", str(path)], input=private_der, check=True)
        subprocess.run([*command, "-verify", "-pubin", "-sigfile", str(path)], input=public_der,
                       stdout=subprocess.DEVNULL, check=True)
        return base64.b64encode(path.read_bytes()).decode()


def prepare(folder: Path, tag: str, notes: str, source: dict, policy: dict, key: str, public_key: str) -> None:
    version = source["CFBundleShortVersionString"]
    if tag != "v" + version:
        raise ValueError("Version and release tag disagree")
    validate_policy(policy, version)
    secret = base64.b64decode(key.strip(), validate=True)
    public = base64.b64decode(public_key.strip(), validate=True)
    if len(public) != 32 or len(secret) not in (32, 64) or (len(secret) == 64 and secret[32:] != public):
        raise ValueError("Invalid Meeting Sparkle key pair")
    ET.register_namespace("sparkle", SPARKLE[1:-1])
    root = ET.Element("rss", version="2.0")
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = "Tally Meeting"
    date = email.utils.format_datetime(datetime.datetime.now(datetime.timezone.utc))
    # Sparkle picks the first supported item of the same build. Intel skips the arm64 item.
    for arch, cpu in (("arm64", 0x0100000C), ("x86_64", 0x01000007)):
        archive = folder / f"Tally-Meeting-{tag}-macOS-{arch}.zip"
        with zipfile.ZipFile(archive) as package:
            info = plistlib.loads(package.read(BUNDLE + "Info.plist"))
            for name in ("CFBundleIdentifier", "CFBundleExecutable", "CFBundleName", "CFBundleDisplayName",
                         "CFBundleVersion", "CFBundleShortVersionString", "LSMinimumSystemVersion"):
                if info.get(name) != source[name]:
                    raise ValueError(f"Unexpected {name} in {archive.name}")
            if (info.get("TallyBuildFlavor") != "official" or info.get("SUPublicEDKey") != public_key.strip()
                    or info.get("SUFeedURL") != RELEASES + "/latest/download/appcast.xml"
                    or info.get("SUVerifyUpdateBeforeExtraction") is not True):
                raise ValueError("Missing official Meeting updater configuration")
            package.getinfo(BUNDLE + "Frameworks/Sparkle.framework/Sparkle")
            for executable in ("TallyMeeting", "tally-meeting-cli"):
                with package.open(BUNDLE + "MacOS/" + executable) as binary:
                    if binary.read(8) != b"\xcf\xfa\xed\xfe" + cpu.to_bytes(4, "little"):
                        raise ValueError(f"Wrong architecture in {archive.name}")
        signature = sign(archive, secret[:32], public)
        item = ET.SubElement(channel, "item")
        ET.SubElement(item, "title").text = "Tally Meeting " + tag
        ET.SubElement(item, "pubDate").text = date
        ET.SubElement(item, "description", {SPARKLE + "format": "plain-text"}).text = notes
        for field, name in (("version", "CFBundleVersion"), ("shortVersionString", "CFBundleShortVersionString"),
                            ("minimumSystemVersion", "LSMinimumSystemVersion")):
            ET.SubElement(item, SPARKLE + field).text = source[name]
        if arch == "arm64":
            ET.SubElement(item, SPARKLE + "hardwareRequirements").text = "arm64"
        ET.SubElement(item, "enclosure", {
            "url": f"{RELEASES}/download/{tag}/{archive.name}", "length": str(archive.stat().st_size),
            "type": "application/octet-stream", SPARKLE + "edSignature": signature, SPARKLE + "os": "macos",
        })
    ET.indent(root)
    ET.ElementTree(root).write(folder / "appcast.xml", xml_declaration=True, encoding="utf-8")
    payload = dict(tag_name=tag, build=int(source["CFBundleVersion"]), minimum_supported_versions=policy)
    (folder / "latest.json").write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("tag")
    parser.add_argument("--notes", type=Path)
    args = parser.parse_args()
    notes = args.notes or ROOT / f".github/releases/{args.tag}.md"
    prepare(args.folder, args.tag, notes.read_text(encoding="utf-8"),
            plistlib.loads((ROOT / "apps/macos/Resources/Info.plist").read_bytes()),
            json.loads((ROOT / "shared/release/minimum_supported_versions.json").read_text(encoding="utf-8")),
            os.environ.pop("TALLY_SPARKLE_PRIVATE_KEY"), os.environ["TALLY_SPARKLE_PUBLIC_KEY"])
