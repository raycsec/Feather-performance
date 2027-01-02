"""Portable regression for the exact simulator dependency probe used by build_arm.sh.

Synthetic manifests and a strict command double test argument shape and rejection;
only the native acceptance run probes Apple's tools and the actual downloaded binaries.
"""
import importlib.util
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    "p14_build_gate", Path(__file__).resolve().parents[1] / "P2UI" / "gate.py"
)
GATE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GATE)
REV = "0123456789abcdef0123456789abcdef01234567"


class SimulatorArchitectures(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.checkout = self.root / "checkouts" / "openssl"
        self.binaries = {}
        for name, package, path in (
            ("IDevice", self.root / "artifacts" / "idevice", "idevice-ios-sim.a"),
            ("OpenSSL", self.checkout / "Frameworks", "OpenSSL.framework/OpenSSL"),
        ):
            framework = package / (name + ".xcframework")
            rows = []
            for identifier, variant in (("ios-arm64", None), ("ios-arm64_x86_64-simulator", "simulator")):
                row = dict(SupportedPlatform="ios", LibraryIdentifier=identifier, BinaryPath=path)
                binary = framework / identifier / path
                binary.parent.mkdir(parents=True)
                binary.write_bytes(b"test fixture")
                if variant:
                    row["SupportedPlatformVariant"] = variant
                    self.binaries[name] = binary
                rows.append(row)
            (framework / "Info.plist").write_bytes(plistlib.dumps({"AvailableLibraries": rows}))

    def run_probe(self, overrides=None):
        responses = {binary: "x86_64 arm64" for binary in self.binaries.values()}
        responses.update(overrides or {})
        queries = []

        def output(*cmd):
            if cmd == ("git", "-C", self.checkout, "rev-parse", "HEAD"):
                return REV
            self.assertEqual(cmd[:3], ("xcrun", "lipo", "-archs"))
            self.assertEqual(len(cmd), 4, "one binary must follow the action")
            queries.append(cmd[3])
            response = responses[cmd[3]]  # only the selected simulator binary is allowed
            if isinstance(response, Exception):
                raise response
            return response

        with patch.object(GATE.controller, "output", side_effect=output), \
             patch.object(GATE.controller.sp, "run", side_effect=AssertionError("unexpected second lipo action")):
            result = GATE.controller.intel_slices(self.root, openssl_revision=REV)
        self.assertCountEqual(queries, self.binaries.values())
        return result

    def test_one_query_per_static_archive_and_framework(self):
        self.assertEqual(self.run_probe({self.binaries["OpenSSL"]: "arm64 x86_64\n"}),
                         {"IDevice": ["arm64", "x86_64"], "OpenSSL": ["arm64", "x86_64"]})

    def test_missing_extra_duplicate_wrong_or_diagnostic_is_not_an_architecture_match(self):
        for name, binary in self.binaries.items():
            for invalid in ("", "arm64", "x86_64", "arm64e x86_64", "arm64 x86_64 i386",
                            "x86_64 arm64 arm64", "Architectures in the fat file: arm64 x86_64"):
                with self.subTest(lib=name, flags=invalid), self.assertRaisesRegex(ValueError, "unexpected simulator"):
                    self.run_probe({binary: invalid})

    def test_lipo_failure_is_never_treated_as_empty_or_satisfied_by_directory_name(self):
        for binary in self.binaries.values():
            with self.subTest(lib=binary.name), self.assertRaises(subprocess.CalledProcessError):
                self.run_probe({binary: subprocess.CalledProcessError(1, ["xcrun", "lipo"])})

    def test_binary_outside_framework_is_not_probed(self):
        binary = self.binaries["IDevice"]
        binary.unlink()
        outside = self.root / "outside"
        outside.touch()
        binary.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "outside selected XCFramework"):
            self.run_probe()
