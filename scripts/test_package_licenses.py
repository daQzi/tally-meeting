import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import package_licenses as legal


class DistributionTests(unittest.TestCase):
    def test_public_grant_and_notices_survive_packaging(self):
        reviewed = json.loads(legal.read(legal.INVENTORY))
        names = legal.check(legal.ROOT, reviewed)
        with patch.dict(os.environ, GITHUB_REPOSITORY="example/project", GITHUB_SHA="a" * 40):
            text = legal.bundle(legal.ROOT, names)
        self.assertTrue(text.startswith("https://github.com/example/project/tree/" + "a" * 40))
        for marker in ("GNU AFFERO GENERAL PUBLIC LICENSE", "COMMERCIAL_LICENSE.md",
                       "AGPL-3.0-only", "APACHE-2.0.txt", "SPARKLE_LICENSE", "QRCODER_LICENSE"):
            self.assertIn(marker, text)
        for name in names:
            self.assertIn(legal.read(legal.ROOT / "THIRD_PARTY_LICENSES" / name).strip(), text)

    def test_release_notes_point_to_same_revision_as_bundle(self):
        with tempfile.TemporaryDirectory() as folder:
            notes = Path(folder) / "notes.md"
            notes.write_text("Release details", encoding="utf-8")
            cmd = [sys.executable, str(legal.ROOT / "scripts/package_licenses.py"), "--release-notes", str(notes)]
            env = dict(os.environ, GITHUB_REPOSITORY="example/project", GITHUB_SHA="b" * 40)
            result = subprocess.run(cmd, check=True, env=env, capture_output=True, encoding="utf-8")
            url = "https://github.com/example/project"
            self.assertIn(url + "/tree/" + env["GITHUB_SHA"], result.stdout)
            self.assertIn(url + "/blob/" + env["GITHUB_SHA"] + "/COMMERCIAL_LICENSE.md", result.stdout)
            self.assertIn("Release details", result.stdout)
            env.pop("GITHUB_SHA")
            self.assertNotEqual(subprocess.run(cmd, env=env, capture_output=True).returncode, 0)

    def test_dependency_and_missing_notice_require_review(self):
        for group in ("dependencies", "notices"):
            reviewed = json.loads(legal.read(legal.INVENTORY))
            reviewed[group].popitem()
            with self.assertRaisesRegex(ValueError, "Review " + group):
                legal.check(legal.ROOT, reviewed)

    def test_incorrect_or_missing_ci_revision(self):
        for revision in ("main", "", "a" * 39, "a" * 40 + "\n"):
            with patch.dict(os.environ, GITHUB_ACTIONS="true", GITHUB_SHA=revision):
                with self.assertRaises(ValueError):
                    legal.source_url()

    def test_stale_or_truncated_bundle_is_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            cmd = [sys.executable, str(legal.ROOT / "scripts/package_licenses.py")]
            subprocess.run(cmd + ["--output", folder], check=True, capture_output=True)
            subprocess.run(cmd + ["--verify", folder], check=True, capture_output=True)
            (Path(folder) / "Tally-Licenses.txt").write_bytes(b"incomplete")
            self.assertNotEqual(subprocess.run(cmd + ["--verify", folder], capture_output=True).returncode, 0)
