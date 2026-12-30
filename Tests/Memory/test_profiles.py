"""Strict allow-list checks using only synthetic decoded metadata; never valid profiles."""
import datetime as dt
import importlib.util
from pathlib import Path
import plistlib
import sys
import unittest
import uuid

sys.dont_write_bytecode = True
root = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("preflight", root / "Scripts/build-with-memory-capabilities.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
now = dt.datetime(2026, 1, 2)
team, bundle = "TESTTEAM12", "example.fixture.Feather"


def profile(host):
    e = {"application-identifier": team + "." + bundle + ("" if host else ".activity"),
         "com.apple.developer.team-identifier": team, "get-task-allow": True}
    if host:
        e.update(dict.fromkeys(mod.MEMORY, True))
    return {"Entitlements": e, "Platform": ["iOS"], "TeamIdentifier": [team], "ApplicationIdentifierPrefix": [team],
            "DeveloperCertificates": [b"fixture-public-id"], "ProvisionedDevices": ["fixture-device"],
            "CreationDate": now - dt.timedelta(days=1), "ExpirationDate": now + dt.timedelta(days=1),
            "UUID": str(uuid.uuid4())}


class Checks(unittest.TestCase):
    def check(self, h, w):
        return mod.inspect_pair(h, w, team, bundle, now)

    def test_valid_fields(self):
        h, w = self.check(profile(True), profile(False))
        self.assertNotEqual(h, w)

    def test_missing_boolean_claims(self):
        for key in mod.MEMORY:
            for value in [None, False, 1, "true"]:
                h = profile(True)
                if value is None:
                    h["Entitlements"].pop(key)
                else:
                    h["Entitlements"][key] = value
                with self.subTest(key=key, value=value), self.assertRaises(mod.Refused):
                    self.check(h, profile(False))

    def test_invalid_metadata(self):
        for changes in [{"Platform": ["macOS"]}, {"TeamIdentifier": ["OTHERTEAMX"]}, {"ExpirationDate": now},
                        {"CreationDate": now + dt.timedelta(days=1)}, {"ProvisionedDevices": ["another"]},
                        {"DeveloperCertificates": [b"another"]}, {"ProvisionsAllDevices": True}, {"UUID": "bad"}]:
            with self.subTest(changes=changes), self.assertRaises(mod.Refused):
                self.check({**profile(True), **changes}, profile(False))

    def test_target_boundaries(self):
        for appid in [team + ".*", team + "." + bundle + ".activity"]:
            h = profile(True)
            h["Entitlements"]["application-identifier"] = appid
            with self.assertRaises(mod.Refused):
                self.check(h, profile(False))
        w = profile(False)
        w["Entitlements"][mod.MEMORY[0]] = True
        with self.assertRaises(mod.Refused):
            self.check(profile(True), w)

    def test_default_no_grant(self):
        for file in (root / "Feather/Supporting Files").glob("*.entitlements"):
            self.assertTrue(set(mod.MEMORY).isdisjoint(plistlib.loads(file.read_bytes())))
        self.assertFalse(list((root / "FeatherActivity").glob("*.entitlements")))
        p = (root / "Feather.xcodeproj/project.pbxproj").read_text()
        self.assertEqual(p.count('FEATHER_DEVICE_HOST_ENTITLEMENTS = "Feather/Supporting Files/Feather.entitlements";'), 2)
        self.assertEqual(p.count('"CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]" = "$(FEATHER_DEVICE_HOST_ENTITLEMENTS)";'), 2)


if __name__ == "__main__":
    unittest.main()
