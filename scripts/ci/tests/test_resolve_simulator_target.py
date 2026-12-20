"""Tests for scripts/ci/resolve_simulator_target.py.

The CI lightweight-checks job runs these on Ubuntu, where CoreSimulator does
not exist. Every test therefore feeds fake `simctl ... -j` payloads into the
pure selection functions instead of calling xcrun.
"""

import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO_ROOT / "scripts" / "ci"))

import resolve_simulator_target as rst

IOS_26_5 = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
IOS_26_4 = "com.apple.CoreSimulator.SimRuntime.iOS-26-4"
IOS_26_9 = "com.apple.CoreSimulator.SimRuntime.iOS-26-9"
IOS_26_10 = "com.apple.CoreSimulator.SimRuntime.iOS-26-10"


def device(udid, name="iPhone 17 Pro", available=True):
    return {
        "udid": udid,
        "name": name,
        "isAvailable": available,
        "state": "Shutdown",
    }


def runtimes(*entries):
    return {
        "runtimes": [
            {
                "identifier": identifier,
                "version": version,
                "isAvailable": True,
                "name": f"iOS {version}",
            }
            for identifier, version in entries
        ]
    }


class SelectTargetTests(unittest.TestCase):
    def test_picks_newest_runtime_when_the_same_name_spans_runtimes(self):
        devices = {
            IOS_26_5: [device("UDID-26-5")],
            IOS_26_4: [device("UDID-26-4")],
        }
        payload = runtimes((IOS_26_5, "26.5"), (IOS_26_4, "26.4"))

        target, reason = rst.select_target(devices, payload, "iPhone 17 Pro")

        self.assertIsNotNone(target)
        self.assertEqual(target.udid, "UDID-26-5")
        self.assertEqual(target.ios_version, "26.5")
        self.assertEqual(target.runtime_identifier, IOS_26_5)
        self.assertIn("multiple runtimes", reason)
        self.assertIn("newest", reason)

    def test_version_order_is_numeric_not_lexical(self):
        # "26.10" must beat "26.9"; plain string comparison would pick "26.9".
        devices = {
            IOS_26_9: [device("UDID-26-9")],
            IOS_26_10: [device("UDID-26-10")],
        }
        payload = runtimes((IOS_26_9, "26.9"), (IOS_26_10, "26.10"))

        target, _ = rst.select_target(devices, payload, "iPhone 17 Pro")

        self.assertEqual(target.udid, "UDID-26-10")
        self.assertEqual(target.ios_version, "26.10")

    def test_returns_none_when_device_is_missing(self):
        devices = {IOS_26_5: [device("OTHER", name="iPhone 16")]}

        target, reason = rst.select_target(
            devices, runtimes((IOS_26_5, "26.5")), "iPhone 17 Pro"
        )

        self.assertIsNone(target)
        self.assertIn("No available", reason)

    def test_ignores_unavailable_devices(self):
        devices = {
            IOS_26_5: [device("UDID-UNAVAILABLE", available=False)],
            IOS_26_4: [device("UDID-AVAILABLE")],
        }
        payload = runtimes((IOS_26_5, "26.5"), (IOS_26_4, "26.4"))

        target, _ = rst.select_target(devices, payload, "iPhone 17 Pro")

        self.assertEqual(target.udid, "UDID-AVAILABLE")
        self.assertEqual(target.ios_version, "26.4")

    def test_returns_none_when_every_match_is_unavailable(self):
        devices = {IOS_26_5: [device("UDID-UNAVAILABLE", available=False)]}

        target, _ = rst.select_target(
            devices, runtimes((IOS_26_5, "26.5")), "iPhone 17 Pro"
        )

        self.assertIsNone(target)

    def test_ignores_non_ios_runtimes(self):
        watch_runtime = "com.apple.CoreSimulator.SimRuntime.watchOS-26-5"
        devices = {watch_runtime: [device("WATCH-UDID")]}
        payload = runtimes((watch_runtime, "26.5"))

        target, _ = rst.select_target(devices, payload, "iPhone 17 Pro")

        self.assertIsNone(target)

    def test_single_match_reason_names_the_runtime(self):
        devices = {IOS_26_5: [device("UDID-26-5")]}

        _, reason = rst.select_target(
            devices, runtimes((IOS_26_5, "26.5")), "iPhone 17 Pro"
        )

        self.assertIn("Only one available", reason)
        self.assertIn(IOS_26_5, reason)


class OutputTests(unittest.TestCase):
    def setUp(self):
        self.target = rst.SimulatorTarget(
            device_name="iPhone 17 Pro",
            udid="74815C59-F2D8-41E2-BEEC-1E9FF785356A",
            ios_version="26.5",
            runtime_identifier=IOS_26_5,
        )

    def test_github_output_contains_every_step_output(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "github-output.txt"
            rst.write_github_output(str(path), self.target)
            content = path.read_text(encoding="utf-8")

        self.assertIn("udid=74815C59-F2D8-41E2-BEEC-1E9FF785356A", content)
        self.assertIn("ios_version=26.5", content)
        self.assertIn(f"runtime_identifier={IOS_26_5}", content)
        self.assertIn("device_name=iPhone 17 Pro", content)

    def test_step_summary_has_the_evidence_line(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "summary.md"
            rst.append_step_summary(str(path), self.target)
            content = path.read_text(encoding="utf-8")

        self.assertEqual(
            content.strip(),
            "Simulator: iPhone 17 Pro · iOS 26.5 · "
            "UDID 74815C59-F2D8-41E2-BEEC-1E9FF785356A",
        )

    def test_evidence_line_names_the_full_udid_and_version(self):
        line = rst.evidence_line(self.target)

        self.assertIn("UDID 74815C59-F2D8-41E2-BEEC-1E9FF785356A", line)
        self.assertIn("iOS 26.5", line)
        self.assertIn(IOS_26_5, line)


class VersionKeyTests(unittest.TestCase):
    def test_orders_versions_numerically(self):
        self.assertGreater(rst.version_key("26.10"), rst.version_key("26.9"))
        self.assertGreater(rst.version_key("26.5"), rst.version_key("26.4"))
        self.assertEqual(rst.version_key(""), ())


if __name__ == "__main__":
    unittest.main()
