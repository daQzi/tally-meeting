import base64
import json
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch
import hashlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sync_endpoints


class SyncEndpointsTests(unittest.TestCase):
    def _make_repo(self, tmp: Path) -> Path:
        net = tmp / "shared" / "network"
        net.mkdir(parents=True)
        (net / "default_endpoints.json").write_text(
            json.dumps(
                {
                    "cloud_url": "",
                    "cloud_entitlement_pubkey": "",
                    "coord_url": "",
                    "relay_url": "",
                    "relay_auth_token": "",
                    "pinned_ca_origins": [],
                    "direct_domains": [],
                    "releases": {
                        "page_url": "https://github.com/daQzi/tally-meeting/releases/",
                        "list_api_url": "https://api.github.com/repos/daQzi/tally-meeting/releases",
                        "latest_api_url": "https://api.github.com/repos/daQzi/tally-meeting/releases/latest",
                        "sparkle_feed_url": "https://github.com/daQzi/tally-meeting/releases/latest/download/appcast.xml",
                    },
                }
            ),
            encoding="utf-8",
        )
        return tmp

    def test_opensource_default_is_empty(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            cfg, ca_path = sync_endpoints.resolve_endpoints(repo, environ={})
            self.assertEqual(cfg["cloud_url"], "")
            self.assertEqual(cfg["coord_url"], "")
            self.assertEqual(cfg["relay_url"], "")
            self.assertEqual(cfg["pinned_ca_origins"], [])
            self.assertIsNone(ca_path)

    def test_local_override_and_ignore_flag_and_env_precedence(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            ca_file = repo / "shared" / "network" / "local-ca.pem"
            ca_file.write_text("-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n", encoding="utf-8")
            (repo / "shared" / "network" / "default_endpoints.local.json").write_text(
                json.dumps(
                    {
                        "cloud_url": "https://203.0.113.10/",
                        "custom_ca_pem_path": "shared/network/local-ca.pem",
                    }
                ),
                encoding="utf-8",
            )
            cfg, ca_path = sync_endpoints.resolve_endpoints(repo, environ={"TALLY_BUILD_FLAVOR": "official"})
            self.assertEqual(cfg["cloud_url"], "https://203.0.113.10")
            self.assertEqual(cfg["pinned_ca_origins"], ["https://203.0.113.10"])
            self.assertEqual(ca_path, ca_file.resolve())

            ignored_cfg, ignored_ca = sync_endpoints.resolve_endpoints(
                repo, environ={"TALLY_IGNORE_LOCAL_ENDPOINTS": "1"}
            )
            self.assertEqual(ignored_cfg["cloud_url"], "")
            self.assertIsNone(ignored_ca)
            for env in ({}, {"TALLY_CLOUD_URL": "https://unexpected.example", "TALLY_CUSTOM_CA_PEM": "/absent"}):
                community, ca = sync_endpoints.resolve_endpoints(repo, environ=env)
                self.assertFalse(community["cloud_url"])
                self.assertFalse(any(community["releases"].values()))
                self.assertIsNone(ca)
            for flavor in ("official", "dev"):
                for url in ("", "http://insecure.example", "https://cloud.example/path"):
                    with self.subTest(flavor=flavor, url=url), self.assertRaises(ValueError):
                        sync_endpoints.resolve_endpoints(repo, environ={
                            "TALLY_BUILD_FLAVOR": flavor, "TALLY_IGNORE_LOCAL_ENDPOINTS": "1", "TALLY_CLOUD_URL": url
                        })
            with self.assertRaises(ValueError):
                sync_endpoints.resolve_endpoints(repo, environ={"TALLY_BUILD_FLAVOR": "offical"})

            env_cfg, env_ca = sync_endpoints.resolve_endpoints(
                repo,
                environ={
                    "TALLY_BUILD_FLAVOR": "official",
                    "TALLY_CLOUD_URL": "https://cloud.example.org",
                    "TALLY_PINNED_CA_ORIGINS": "https://cloud.example.org:8443",
                    "TALLY_DIRECT_DOMAINS": "*.Example.org, example.org",
                },
            )
            self.assertEqual(env_cfg["cloud_url"], "https://cloud.example.org")
            self.assertEqual(env_cfg["pinned_ca_origins"], ["https://cloud.example.org:8443"])
            self.assertEqual(env_cfg["direct_domains"], ["example.org"])
            self.assertEqual(env_ca, ca_file.resolve())

    def test_switching_editions_isolates_identity_updates_and_cloud(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            out = repo / "bundle"
            plist = repo / "Info.plist"
            feed = "https://github.com/daQzi/tally-meeting/releases/latest/download/appcast.xml"
            plist.write_bytes(plistlib.dumps({"SUFeedURL": feed}))
            ca = repo / "test.pem"
            ca.write_text("-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n", encoding="utf-8")
            for flavor, label, suffix in (("official", "", ""), ("dev", " Dev", ".dev"),
                                          ("opensource", " Open Source", ".opensource")):
                with self.subTest(flavor=flavor):
                    host = f"{flavor}.example.test"
                    origin = f"https://{host}"
                    path = sync_endpoints.emit_meeting_bundle(out, repo, environ={
                        "TALLY_BUILD_FLAVOR": flavor, "TALLY_CLOUD_URL": origin,
                        "TALLY_CUSTOM_CA_PEM": str(ca), "TALLY_SU_FEED_URL": feed,
                        "TALLY_SPARKLE_PUBLIC_KEY": base64.b64encode(bytes(range(32))).decode(),
                    }, macos_info_plist=plist)
                    info = plistlib.loads(plist.read_bytes())
                    payload = json.loads(path.read_text(encoding="utf-8"))
                    cloud = flavor != "opensource"
                    self.assertEqual(info["TallyBuildFlavor"], flavor)
                    self.assertEqual(info["CFBundleIdentifier"], "app.tally.meeting" + suffix)
                    self.assertEqual(info["CFBundleDisplayName"], "Tally Meeting" + label)
                    self.assertEqual(payload["build_flavor"], flavor)
                    self.assertEqual(payload["cloud_url"], origin if cloud else "")
                    self.assertEqual(payload["pinned_ca_origins"], [origin] if cloud else [])
                    domains = info.get("NSAppTransportSecurity", {}).get("NSExceptionDomains", {})
                    self.assertEqual(list(domains), [host] if cloud else [])
                    self.assertEqual((out / "custom-ca.pem").exists(), cloud)
                    self.assertEqual(info.get("SUFeedURL"), feed if flavor == "official" else None)
                    self.assertEqual("SUPublicEDKey" in info, flavor == "official")
                    self.assertEqual(info.get("SUVerifyUpdateBeforeExtraction"), True if flavor == "official" else None)
                    self.assertEqual(any(payload["releases"].values()), flavor == "official")

    def test_official_macos_rejects_missing_key_and_wrong_product_feed(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            plist = repo / "Info.plist"
            plist.write_bytes(plistlib.dumps({}))
            for overrides in ({}, {"TALLY_SPARKLE_PUBLIC_KEY": "AA=="}, {
                "TALLY_SPARKLE_PUBLIC_KEY": base64.b64encode(bytes(range(32))).decode(),
                "TALLY_SU_FEED_URL": "https://github.com/daQzi/tally-agent/releases/latest/download/appcast.xml",
            }):
                with self.subTest(fields=list(overrides)), self.assertRaises(ValueError):
                    sync_endpoints.emit_meeting_bundle(repo / "bundle", repo, environ={
                        "TALLY_BUILD_FLAVOR": "official", "TALLY_CLOUD_URL": "https://cloud.example.test", **overrides
                    }, macos_info_plist=plist)

    def test_pins_and_custom_ca_must_match_meeting_cloud(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            ca = repo / "test.pem"
            ca.write_text("-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n", encoding="utf-8")
            origin = "https://cloud.example.test"
            for env in ({"TALLY_PINNED_CA_ORIGINS": origin},
                        {"TALLY_PINNED_CA_ORIGINS": origin + ":8443", "TALLY_CUSTOM_CA_PEM": str(ca)}):
                with self.subTest(env=env), self.assertRaises(ValueError):
                    sync_endpoints.emit_meeting_bundle(repo / "bundle", repo, environ={
                        "TALLY_BUILD_FLAVOR": "dev", "TALLY_CLOUD_URL": origin, **env,
                    })

    def test_emit_meeting_bundle_strips_agent_fields_and_cleans_stale_ca(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            out = repo / "bundle"
            ca_file = repo / "ca.pem"
            ca_file.write_text("-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n", encoding="utf-8")

            json_path = sync_endpoints.emit_meeting_bundle(
                out,
                repo,
                environ={
                    "TALLY_BUILD_FLAVOR": "official",
                    "TALLY_CLOUD_URL": "https://203.0.113.20",
                    "TALLY_COORD_URL": "https://coord.example.org",
                    "TALLY_RELAY_URL": "https://relay.example.org",
                    "TALLY_CUSTOM_CA_PEM": str(ca_file),
                },
            )
            payload = json.loads(json_path.read_text(encoding="utf-8"))
            self.assertEqual(payload["cloud_url"], "https://203.0.113.20")
            self.assertEqual(payload["pinned_ca_origins"], ["https://203.0.113.20"])
            self.assertNotIn("coord_url", payload)
            self.assertNotIn("relay_url", payload)
            self.assertNotIn("relay_auth_token", payload)
            self.assertTrue((out / "custom-ca.pem").is_file())

            # Re-emitting without a custom CA must remove stale custom-ca.pem
            sync_endpoints.emit_meeting_bundle(out, repo, environ={"TALLY_IGNORE_LOCAL_ENDPOINTS": "1"})
            self.assertFalse((out / "custom-ca.pem").exists())

    def test_emit_meeting_bundle_scopes_macos_ats_only_for_custom_ca(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            out = repo / "bundle"
            plist_path = repo / "Info.plist"
            with plist_path.open("wb") as f:
                plistlib.dump({"CFBundleIdentifier": "app.tally.meeting"}, f)
            ca_file = repo / "ca.pem"
            ca_file.write_text("-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n", encoding="utf-8")

            sync_endpoints.emit_meeting_bundle(
                out,
                repo,
                environ={
                    "TALLY_BUILD_FLAVOR": "official",
                    "TALLY_SPARKLE_PUBLIC_KEY": base64.b64encode(bytes(range(32))).decode(),
                    "TALLY_CLOUD_URL": "https://203.0.113.20:8443",
                    "TALLY_CUSTOM_CA_PEM": str(ca_file),
                },
                macos_info_plist=plist_path,
            )
            with plist_path.open("rb") as f:
                plist_data = plistlib.load(f)
            ats = plist_data.get("NSAppTransportSecurity")
            self.assertIsInstance(ats, dict)
            self.assertNotIn("NSAllowsArbitraryLoads", ats)
            domains = ats.get("NSExceptionDomains", {})
            self.assertEqual(list(domains.keys()), ["203.0.113.20"])
            self.assertEqual(
                domains["203.0.113.20"],
                {
                    "NSExceptionAllowsInsecureHTTPLoads": False,
                    "NSExceptionMinimumTLSVersion": "TLSv1.2",
                    "NSExceptionRequiresForwardSecrecy": False,
                },
            )

            # Public-CA cloud URL without custom CA must not keep ATS exceptions
            sync_endpoints.emit_meeting_bundle(
                out,
                repo,
                environ={
                    "TALLY_BUILD_FLAVOR": "official",
                    "TALLY_SPARKLE_PUBLIC_KEY": base64.b64encode(bytes(range(32))).decode(),
                    "TALLY_IGNORE_LOCAL_ENDPOINTS": "1",
                    "TALLY_CLOUD_URL": "https://cloud.example.org",
                },
                macos_info_plist=plist_path,
            )
            with plist_path.open("rb") as f:
                cleared = plistlib.load(f)
            self.assertNotIn("NSAppTransportSecurity", cleared)

    def test_check_repo_catches_forbidden_literals_and_non_empty_defaults(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            src = repo / "apps" / "sample"
            src.mkdir(parents=True)
            (src / "Foo.swift").write_text('let host = "192.0.2.17"\n', encoding="utf-8")
            (repo / "shared" / "network" / "default_endpoints.json").write_text(
                json.dumps(
                    {
                        "cloud_url": "https://cloud.example.org",
                        "coord_url": "",
                        "relay_url": "",
                        "relay_auth_token": "",
                        "pinned_ca_origins": [],
                        "direct_domains": [],
                        "releases": {
                            "page_url": "https://github.com/daQzi/tally-meeting/releases/",
                            "list_api_url": "https://api.github.com/repos/daQzi/tally-meeting/releases",
                            "latest_api_url": "https://api.github.com/repos/daQzi/tally-meeting/releases/latest",
                            "sparkle_feed_url": "https://github.com/daQzi/tally-meeting/releases/latest/download/appcast.xml",
                        },
                    }
                ),
                encoding="utf-8",
            )
            digest = hashlib.sha256(b"192.0.2.17").hexdigest()
            with patch.object(sync_endpoints, "BLOCKED_HOST_HASHES", {digest}):
                errors = sync_endpoints.check_repo(repo)
            self.assertTrue(any("cloud_url" in e for e in errors))
            self.assertTrue(any("Forbidden hardcoded literal" in e and "Foo.swift" in e for e in errors))


if __name__ == "__main__":
    unittest.main()
