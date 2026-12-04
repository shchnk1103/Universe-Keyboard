"""Invariants for the fast build workflow."""

import fcntl
import importlib.util
import os
import plistlib
import re
import signal
import subprocess
import sys
import tempfile
import time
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
                mock.patch.object(self.runner, "shared_cache_root", return_value=Path(tmp)), \
                mock.patch("sys.argv", ["fast_test", "--base", "base"]), \
                mock.patch.object(self.runner, "changed_paths", return_value=["Packages/KeyboardCore/a.swift"]), \
                mock.patch.object(self.runner, "run") as run:
            os.environ.pop("KOS_FAST_CACHE", None)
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

    def test_method_selector_requires_the_full_signature(self):
        # B1: testFoo(bar:) passing must not satisfy a request for testFoo(baz:).
        result = {"testNodes": [{"nodeType": "Unit test bundle", "name": "T", "children": [
            {"nodeType": "Test Suite", "name": "C", "children": [
                {"nodeType": "Test Case", "name": "testFoo(bar:)", "result": "Passed"}]}]}]}
        self.assertTrue(self.runner.suites_executed(result, ["T/C/testFoo(bar:)"]))
        self.assertFalse(self.runner.suites_executed(result, ["T/C/testFoo(baz:)"]))

    def test_no_argument_method_selector_matches_parenthesized_name(self):
        # B1 (r11): xcresulttool records a no-argument method as `testFoo()`,
        # while a Target/Class/testFoo selector is written without parentheses.
        # The bare selector must match the recorded `testFoo()` and `testFoo`.
        result = {"testNodes": [{"nodeType": "Test Plan", "children": [
            {"nodeType": "Unit test bundle", "name": "RimeBridgeTests", "children": [
                {"nodeType": "Test Suite", "name": "LunaT9VerifySeamTests", "children": [
                    {"nodeType": "Test Case", "name": "testVerifyEntryContracts()", "result": "Passed"}]}]}]}]}
        self.assertTrue(
            self.runner.suites_executed(
                result, ["RimeBridgeTests/LunaT9VerifySeamTests/testVerifyEntryContracts"]))
        result["testNodes"][0]["children"][0]["children"][0]["children"][0]["name"] = \
            "testVerifyEntryContracts"
        self.assertTrue(
            self.runner.suites_executed(
                result, ["RimeBridgeTests/LunaT9VerifySeamTests/testVerifyEntryContracts"]))

    def test_no_argument_selector_still_rejects_argument_label_mismatch(self):
        # The bare-name match must stay exact: testFoo must not satisfy
        # testFoo(bar:) recorded as passed, and vice versa.
        result = {"testNodes": [{"nodeType": "Test Plan", "children": [
            {"nodeType": "Unit test bundle", "name": "T", "children": [
                {"nodeType": "Test Suite", "name": "C", "children": [
                    {"nodeType": "Test Case", "name": "testFoo(bar:)", "result": "Passed"}]}]}]}]}
        self.assertFalse(self.runner.suites_executed(result, ["T/C/testFoo"]))
        result["testNodes"][0]["children"][0]["children"][0]["children"][0]["name"] = "testFoo"
        self.assertFalse(self.runner.suites_executed(result, ["T/C/testFoo(bar:)"]))
        result["testNodes"][0]["children"][0]["children"][0]["children"][0]["name"] = "testFoo"
        self.assertFalse(self.runner.suites_executed(result, ["T/C/testFoo(bar:)"]))

    def test_cache_outside_the_shared_root_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            scratch = Path(tmp) / "KOS-TASK" / "scratch" / "fast-cache"
            shared = Path(tmp) / "Universe-Keyboard" / "_cache" / "local"
            with mock.patch.object(self.runner, "shared_cache_root", return_value=shared.parent):
                with mock.patch.dict(os.environ, {"KOS_FAST_CACHE": str(scratch)}):
                    with self.assertRaises(RuntimeError):
                        self.runner.resolve_fast_cache()
                with mock.patch.dict(os.environ, {"KOS_FAST_CACHE": str(shared)}):
                    self.assertEqual(self.runner.resolve_fast_cache(), shared.resolve())

    def test_home_override_and_symlinked_shared_cache_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()
            task_scratch = Path(tmp) / "task" / "scratch"
            task_scratch.mkdir(parents=True)
            with mock.patch.object(Path, "home", return_value=home):
                with mock.patch.dict(os.environ, {"KOS_HOME": str(task_scratch)}):
                    with self.assertRaises(RuntimeError):
                        self.runner.shared_cache_root()
                kos_home = home / (".kos" + "-work")
                shared_parent = kos_home / "Universe-Keyboard"
                shared_parent.mkdir(parents=True)
                (shared_parent / "_cache").symlink_to(task_scratch, target_is_directory=True)
                with mock.patch.dict(os.environ, {"KOS_HOME": str(kos_home)}):
                    with self.assertRaises(RuntimeError):
                        self.runner.shared_cache_root()

    def test_slot_lock_survives_wrapper_termination(self):
        # B2: the wrapper is killed while its child is still running. The slot
        # lock has to stay held until that child exits.
        with tempfile.TemporaryDirectory() as tmp:
            lock = Path(tmp) / "xcode-0.lock"
            wrapper = subprocess.Popen(
                [sys.executable, "-c",
                 "import importlib.util, sys\n"
                 "spec = importlib.util.spec_from_file_location('fast_test', sys.argv[1])\n"
                 "mod = importlib.util.module_from_spec(spec)\n"
                 "spec.loader.exec_module(mod)\n"
                 "mod.run([sys.executable, '-c', 'import time; time.sleep(60)'], lock=sys.argv[2])\n",
                 str(ROOT / "scripts/ci/fast_test.py"), str(lock)])
            try:
                self.assertTrue(_wait_until(_lock_held, lock), "locker never acquired the slot")
                self.assertTrue(_wait_until(lambda pid: len(_descendants(pid)) >= 2, wrapper.pid),
                                "locker did not start its child")
                descendants = _descendants(wrapper.pid)
                self.assertGreaterEqual(len(descendants), 2)
                os.kill(wrapper.pid, signal.SIGKILL)
                wrapper.wait(timeout=5)
                self.assertTrue(_lock_held(lock), "killing the wrapper released the slot lock")
            finally:
                for pid in _descendants(wrapper.pid) + descendants:
                    try:
                        os.kill(pid, signal.SIGKILL)
                    except OSError:
                        pass
                wrapper.wait(timeout=5)
            self.assertTrue(_wait_until(lambda path: not _lock_held(path), lock),
                            "slot remained locked after all children exited")


def _lock_held(path):
    if not Path(path).exists():
        return False
    fd = os.open(str(path), os.O_RDWR)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    else:
        fcntl.flock(fd, fcntl.LOCK_UN)
        return False
    finally:
        os.close(fd)


def _wait_until(predicate, argument, attempts=50):
    for _ in range(attempts):
        if predicate(argument):
            return True
        time.sleep(0.05)
    return False


def _descendants(pid):
    found = []
    pending = [pid]
    while pending:
        current = pending.pop()
        listed = subprocess.run(["pgrep", "-P", str(current)], capture_output=True, text=True)
        if listed.returncode != 0:
            continue
        for line in listed.stdout.split():
            child = int(line)
            found.append(child)
            pending.append(child)
    return found


class SharedCacheTests(unittest.TestCase):
    def test_hygiene_deletes_orphans_without_touching_live_fast_cache(self):
        def load(name):
            spec = importlib.util.spec_from_file_location(name, ROOT / "scripts/kos" / (name + ".py"))
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module

        artifacts = load("kos_hygiene_artifacts")
        derived = load("kos_hygiene_derived_data")
        with tempfile.TemporaryDirectory() as tmp:
            kos_root = Path(tmp) / "Universe-Keyboard"
            task = kos_root / "KOS-OLD"
            scratch_file = task / "scratch" / "build" / "orphan.o"
            scratch_file.parent.mkdir(parents=True)
            scratch_file.write_bytes(b"orphan")
            cache = kos_root / "_cache"
            lock = cache / "locks" / "xcode-0.lock"
            lock.parent.mkdir(parents=True)
            lock.write_bytes(b"live lock")
            core_lock = cache / "core.lock"
            core_lock.write_bytes(b"core lock")
            live = cache / "slot-0" / "DerivedData" / "build.o"
            live.parent.mkdir(parents=True)
            live.write_bytes(b"live build")
            # Also make the protected cache look like an orphaned DerivedData candidate.
            protected = cache / "Universe_Keyboard-protected"
            orphan = kos_root / "derived" / "Universe_Keyboard-orphan"
            for directory in (protected, orphan):
                directory.mkdir(parents=True)
                with (directory / "info.plist").open("wb") as stream:
                    plistlib.dump({"WorkspacePath": str(task / "worktree" / "project.xcodeproj")}, stream)
                os.utime(directory / "info.plist", (1, 1))
                os.utime(directory, (1, 1))
            receipts = []
            with lock.open("r+b") as handle:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                artifacts.collect_artifacts(task, 20, 200, True,
                                            lambda row, operation: (receipts.append(row), operation()),
                                            protected_segments=set())
                for root in (cache, orphan.parent):
                    derived.collect_derived_data(root, "Universe Keyboard", kos_root, task / "worktree",
                                                 Path(tmp) / "main", 1, True,
                                                 lambda row, operation: (receipts.append(row.copy()), operation()))
                self.assertFalse(scratch_file.exists())
                self.assertFalse(orphan.exists())
                self.assertTrue(protected.is_dir())
                self.assertEqual(live.read_bytes(), b"live build")
                self.assertEqual(core_lock.read_bytes(), b"core lock")
                self.assertEqual(lock.read_bytes(), b"live lock")
                self.assertTrue(_lock_held(lock))
                self.assertGreaterEqual(len(receipts), 2)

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
