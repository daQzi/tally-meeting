import base64
import json
import plistlib
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

import prepare_updates as updates


class PrepareUpdatesTests(unittest.TestCase):
    def test_policy(self):
        updates.validate_policy({"stable": {"macos": "0.10.0"}, "beta": {"windows": "0.11.0-beta.2"}}, "0.11.0-beta.10")
        for policy in [{"other": {}}, {"stable": {"android": "0.9.0"}}, {"beta": {"windows": "0.11.0"}},
                       {"stable": {"macos": "0.10.0-beta"}}, {"beta": {"macos": "0.10.0-beta.01"}}]:
            with self.subTest(policy=policy), self.assertRaises(ValueError):
                updates.validate_policy(policy, "0.11.0-beta.10")

    def test_current_release_policy(self):
        info = plistlib.loads((updates.ROOT / "apps/macos/Resources/Info.plist").read_bytes())
        policy = json.loads((updates.ROOT / "shared/release/minimum_supported_versions.json").read_text())
        updates.validate_policy(policy, info["CFBundleShortVersionString"])

    def test_signs_both_architectures_and_checks_bundle_identity(self):
        private = subprocess.check_output(["openssl", "genpkey", "-algorithm", "ED25519", "-outform", "DER"])
        public = subprocess.check_output(["openssl", "pkey", "-inform", "DER", "-pubout", "-outform", "DER"], input=private)
        seed = base64.b64encode(private[-32:]).decode()
        public_key = base64.b64encode(public[-32:]).decode()
        source = plistlib.loads((updates.ROOT / "apps/macos/Resources/Info.plist").read_bytes())
        tag = "v" + source["CFBundleShortVersionString"]
        info = dict(source, TallyBuildFlavor="official", SUPublicEDKey=public_key, SUVerifyUpdateBeforeExtraction=True,
                    SUFeedURL=updates.RELEASES + "/latest/download/appcast.xml")
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)

            def archive(arch, cpu):
                with zipfile.ZipFile(folder / f"Tally-Meeting-{tag}-macOS-{arch}.zip", "w") as package:
                    package.writestr(updates.BUNDLE + "Info.plist", plistlib.dumps(info))
                    package.writestr(updates.BUNDLE + "Frameworks/Sparkle.framework/Sparkle", "test")
                    for executable in ("TallyMeeting", "tally-meeting-cli"):
                        package.writestr(updates.BUNDLE + "MacOS/" + executable, b"\xcf\xfa\xed\xfe" + cpu.to_bytes(4, "little"))

            archive("arm64", 0x0100000C)
            archive("x86_64", 0x01000007)
            updates.prepare(folder, tag, "A & B", source, {}, seed, public_key)
            items = ET.parse(folder / "appcast.xml").findall("channel/item")
            self.assertEqual(len(items), 2)
            self.assertEqual(items[0].findtext(updates.SPARKLE + "hardwareRequirements"), "arm64")
            self.assertIsNone(items[1].find(updates.SPARKLE + "hardwareRequirements"))
            for item, arch in zip(items, ["arm64", "x86_64"]):
                enclosure = item.find("enclosure")
                self.assertEqual(item.findtext(updates.SPARKLE + "version"), source["CFBundleVersion"])
                self.assertEqual(item.findtext("description"), "A & B")
                self.assertEqual(enclosure.get("url"), f"{updates.RELEASES}/download/{tag}/Tally-Meeting-{tag}-macOS-{arch}.zip")
                self.assertEqual(len(base64.b64decode(enclosure.get(updates.SPARKLE + "edSignature"))), 64)
            self.assertEqual(json.loads((folder / "latest.json").read_text())["tag_name"], tag)
            with self.assertRaises(subprocess.CalledProcessError):
                updates.prepare(folder, tag, "", source, {}, base64.b64encode(bytes(32)).decode(), public_key)
            archive("x86_64", 0x0100000C)
            with self.assertRaisesRegex(ValueError, "architecture"):
                updates.prepare(folder, tag, "", source, {}, seed, public_key)
            info["CFBundleIdentifier"] = "app.tally.meeting.dev"
            archive("arm64", 0x0100000C)
            with self.assertRaisesRegex(ValueError, "CFBundleIdentifier"):
                updates.prepare(folder, tag, "", source, {}, seed, public_key)
