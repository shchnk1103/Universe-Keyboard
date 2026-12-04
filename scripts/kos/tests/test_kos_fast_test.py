"""Invariants for the fast build workflow."""

import importlib.util
import os
import plistlib
import re
import tempfile
import unittest
from unittest import mock
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
WORKFLOW = ROOT / ".github/workflows/swift6-quality.yml"


class BuildWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        text = WORKFLOW.read_text()
        cls.jobs = dict(re.findall(r"(?ms)^  ([a-z_]+):\n(.*?)(?=^  [a-z_]+:\n|\Z)", text))

    def test_fast_runner_exists(self):
        self.assertTrue((ROOT / "scripts/ci/fast_test.sh").is_file())

    def test_history_dependent_jobs_keep_full_checkout(self):
        for job in ("classify_change", "lightweight_checks", "format_swift"):
            with self.subTest(job=job):
                self.assertIn("fetch-depth: 0", self.jobs[job])

    def test_heavy_jobs_use_scoped_caches_and_strict_swift(self):
        for job in ("test_rimebridge", "test_app_keyboard", "test_rime_sync_keychain", "build_release"):
            with self.subTest(job=job):
                body = self.jobs[job]
                for required in ("fetch-depth: 1", "actions/cache@v4", "config/rime-vendor-manifest.env",
                                 "${{ github.job }}", "${{ steps.xcode_version.outputs.version }}",
                                 "-clonedSourcePackagesDirPath", "-derivedDataPath",
                                 "SWIFT_STRICT_CONCURRENCY=complete", "SWIFT_TREAT_WARNINGS_AS_ERRORS=YES"):
                    self.assertIn(required, body)


class FastRunnerBehaviorTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("fast_test", ROOT / "scripts/ci/fast_test.py")
        self.runner = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.runner)

    def test_core_only_routing_excludes_mixed_and_empty_changes(self):
        self.assertTrue(self.runner.core_only(["Packages/KeyboardCore/Sources/Foo.swift"]))
        self.assertFalse(self.runner.core_only(["Packages/KeyboardCore/Sources/Foo.swift", "docs/a.md"]))
        self.assertFalse(self.runner.core_only([]))

    def test_core_only_invokes_strict_swift_without_xcode(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.dict(os.environ, {"KOS_FAST_CACHE": tmp}), \
                mock.patch("sys.argv", ["fast_test", "--base", "base"]), \
                mock.patch.object(self.runner, "changed_paths", return_value=["Packages/KeyboardCore/a.swift"]), \
                mock.patch.object(self.runner, "run") as run:
            self.runner.main()
        command = run.call_args.args[0]
        self.assertEqual(command[:2], ["swift", "test"])
        self.assertIn("-strict-concurrency=complete", command)
        self.assertIn("-warnings-as-errors", command)

    def test_every_requested_suite_needs_a_test(self):
        result = {"testNodes": [{"nodeType": "Test Plan", "children": [
            {"nodeType": "Unit test bundle", "name": "RimeBridgeTests", "children": [
                {"nodeType": "Test Suite", "name": "One", "children": [
                    {"nodeType": "Test Case", "name": "testExample()", "result": "Passed"}]}]}]}]}
        self.assertTrue(self.runner.suites_executed(result, ["RimeBridgeTests/One"]))
        self.assertFalse(self.runner.suites_executed(result, ["RimeBridgeTests/One", "RimeBridgeTests/Missing"]))
        self.assertFalse(self.runner.suites_executed(result, ["OtherTests/One"]))
        result["testNodes"][0]["children"][0]["children"][0]["children"][0]["result"] = "Skipped"
        self.assertFalse(self.runner.suites_executed(result, ["RimeBridgeTests/One"]))


class SharedCacheTests(unittest.TestCase):
    def test_shared_cache_is_never_an_orphan(self):
        spec = importlib.util.spec_from_file_location(
            "derived_data", ROOT / "scripts/kos/kos_hygiene_derived_data.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            kos_root = Path(tmp) / "Universe-Keyboard"
            task = kos_root / "KOS-OLD" / "worktree"
            cache = kos_root / "_cache" / "Universe_Keyboard-123"
            cache.mkdir(parents=True)
            with (cache / "info.plist").open("wb") as stream:
                plistlib.dump({"WorkspacePath": str(task / "project.xcodeproj")}, stream)
            os.utime(cache / "info.plist", (1, 1))
            os.utime(cache, (1, 1))
            row = module._inspect(cache, kos_root, task, Path(tmp) / "main", 60)
            self.assertEqual(row["decision"], "KEEP")


if __name__ == "__main__":
    unittest.main()
