#!/usr/bin/env python3
"""KOS-SINGLE-ENTRY-PHASE1B-001: final live-import convergence tests.

Phase 1b converts the remaining live tools to exec forwarders.  The guard
proves that no active Python entry under ``tools/`` imports the shared
deployment modules, then executes each forwarder once to catch entry-path
regressions before those modules are removed.
"""
from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS_DIR = Path(__file__).resolve().parent.parent
LIVE_ROOT = Path(
    os.environ.get("KOS_LIVE_TOOLS")
    or Path(os.environ.get("KOS_HOME", Path.home() / (".kos" + "-work")))
    / "Universe-Keyboard"
    / "tools"
)
SHARED_MODULES = ("clauses_spec", "kos_terminal_status")
FORWARDER_TARGETS = ("kos-board.py", "kos-pm-poll.py", "kos-seat-preflight.py")
FORWARDER_COMMANDS = {
    "kos-board.py": ("lines",),
    "kos-pm-poll.py": ("--unacked", "--json"),
    "kos-seat-preflight.py": ("--department", "code"),
}

# Business exit codes per tool.  Exit 2 is NOT an error for
# kos-seat-preflight.py: preflight mode documents 2 = department pool full
# (or no members / below --require-free).  It IS an error for the other two.
ACCEPTABLE_EXIT_CODES = {
    "kos-board.py": {0},
    "kos-pm-poll.py": {0},
    "kos-seat-preflight.py": {0, 2},
}

# Positive evidence that an exit-2 from seat-preflight came from its own
# business path (textual FREE=n/m count, JSON payload, or the empty-pool
# message).  Without one, exit 2 is ambiguous and treated as breakage.
SEAT_PREFLIGHT_BUSINESS_MARKERS = (
    "FREE=",
    '"free"',
    "pool has no members",
)

# Markers of a genuinely broken forwarder.  "can't open file" is python's own
# exit-2 message for a missing entry path, so it must fail even though the
# numeric exit code matches a full pool.
BROKEN_FORWARDER_MARKERS = (
    "ImportError",
    "ModuleNotFoundError",
    "Traceback (most recent call last)",
    "can't open file",
    "forwarder target",
    "状态源不可用",
)


def _run_script(path: Path, *args: str) -> subprocess.CompletedProcess[str]:
    """Execute an arbitrary python entry in the same clean environment."""
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    merged.pop("KOS_HOME", None)
    return subprocess.run(
        ["/usr/bin/env", "python3", "-I", "-B", str(path), *args],
        capture_output=True,
        text=True,
        env=merged,
    )


def _run_live(script: str, *args: str, require_uk_repo: bool = True) -> subprocess.CompletedProcess[str]:
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    if require_uk_repo:
        merged.setdefault("UK_REPO", str(REPO))
    else:
        merged.pop("UK_REPO", None)
    merged.pop("KOS_HOME", None)
    return subprocess.run(
        ["/usr/bin/env", "python3", "-I", "-B", str(LIVE_ROOT / script), *args],
        capture_output=True,
        text=True,
        env=merged,
    )


def _forwarder_failure(script: str, proc: subprocess.CompletedProcess[str]) -> str | None:
    """Classify a forwarder run; return a failure reason or None when healthy.

    A business exit code is accepted only when the output does not carry a
    broken-forwarder marker.  This keeps the guard tool-aware: seat-preflight's
    pool-full exit 2 passes, while an ImportError, a missing entry path, or the
    same exit code from kos-board.py / kos-pm-poll.py still fails.
    """
    text = proc.stdout + proc.stderr
    for marker in BROKEN_FORWARDER_MARKERS:
        if marker in text:
            return f"{script}: broken forwarder ({marker!r})"
    acceptable = ACCEPTABLE_EXIT_CODES[script]
    if proc.returncode not in acceptable:
        return f"{script}: unexpected exit {proc.returncode}"
    if script == "kos-seat-preflight.py" and proc.returncode == 2:
        # Exit 2 only counts as the pool-full business signal with evidence.
        if not any(marker in text for marker in SEAT_PREFLIGHT_BUSINESS_MARKERS):
            return f"{script}: exit 2 without pool-full business output"
    return None


class LiveImporterGuardTests(unittest.TestCase):
    """No active live entry may retain a direct shared-module dependency."""

    def test_no_active_live_entry_imports_shared_modules(self) -> None:
        if not LIVE_ROOT.is_dir():
            self.skipTest("live tools tree unavailable")
        offenders: list[str] = []
        for path in LIVE_ROOT.glob("*.py"):
            text = path.read_text(encoding="utf-8")
            for module in SHARED_MODULES:
                if f"import {module}" in text:
                    offenders.append(f"{path.name}: {module}")
        self.assertEqual(offenders, [])


class LiveForwarderSmokeTests(unittest.TestCase):
    """Each converted live entry must dispatch successfully to repo code."""

    def setUp(self) -> None:
        if not (LIVE_ROOT / "kos-board.py").is_file():
            self.skipTest("live tools tree unavailable")

    def test_live_entries_execute_without_import_error(self) -> None:
        for script in FORWARDER_TARGETS:
            with self.subTest(script=script):
                proc = _run_live(script, *FORWARDER_COMMANDS[script])
                failure = _forwarder_failure(script, proc)
                self.assertIsNone(failure, failure)


class DefaultLiveInvocationRegressionTests(unittest.TestCase):
    """Default live callers must reach live authority while main is behind."""

    def test_default_invocation_does_not_require_uk_repo(self) -> None:
        if not LIVE_ROOT.is_dir():
            self.skipTest("live tools tree unavailable")
        for script in FORWARDER_TARGETS:
            with self.subTest(script=script):
                proc = _run_live(script, *FORWARDER_COMMANDS[script],
                                 require_uk_repo=False)
                failure = _forwarder_failure(script, proc)
                self.assertIsNone(failure, failure)
                self.assertNotIn("usage: kos-board.py", proc.stdout + proc.stderr)


class ForwarderHealthClassificationTests(unittest.TestCase):
    """The guard must separate business exit codes from forwarder breakage.

    `kos-seat-preflight.py` exits 2 when the department pool is full — a normal
    business outcome that must not read as a broken forwarder.  The same exit
    code, however, is what python reports for a missing entry path, so exit 2
    cannot be accepted blindly.
    """

    def _fake_forwarder(self, source: str) -> Path:
        tmp = Path(tempfile.mkdtemp(prefix="kos-live-shim-"))
        self.addCleanup(shutil.rmtree, str(tmp), True)
        script = tmp / "fake-forwarder.py"
        script.write_text(source, encoding="utf-8")
        return script

    def test_free_seats_exit_zero_is_healthy(self) -> None:
        script = self._fake_forwarder(
            "import sys\n"
            "print('Ivy  Executor  FREE')\n"
            "print('FREE=1/3')\n"
            "sys.exit(0)\n")
        proc = _run_script(script)
        self.assertEqual(proc.returncode, 0)
        self.assertIsNone(_forwarder_failure("kos-seat-preflight.py", proc))

    def test_pool_full_exit_two_is_a_business_outcome(self) -> None:
        script = self._fake_forwarder(
            "import sys\n"
            "print('Ivy  Executor  OCCUPIED  badge=工作中')\n"
            "print('FREE=0/3')\n"
            "sys.exit(2)\n")
        proc = _run_script(script)
        self.assertEqual(proc.returncode, 2)
        self.assertIsNone(_forwarder_failure("kos-seat-preflight.py", proc))

    def test_empty_pool_exit_two_is_a_business_outcome(self) -> None:
        script = self._fake_forwarder(
            "import sys\n"
            "print('kos-seat-preflight.py: pool has no members：bogus（部门池无成员）',"
            " file=sys.stderr)\n"
            "sys.exit(2)\n")
        proc = _run_script(script)
        self.assertIsNone(_forwarder_failure("kos-seat-preflight.py", proc))

    def test_import_error_still_fails_the_guard(self) -> None:
        script = self._fake_forwarder("import definitely_missing_shared_module\n")
        proc = _run_script(script)
        self.assertIsNotNone(_forwarder_failure("kos-seat-preflight.py", proc))

    def test_missing_entry_path_exit_two_is_still_a_failure(self) -> None:
        # python exits 2 with "can't open file" when the entry path is gone —
        # the same code as a full pool, so the guard must inspect the output.
        tmp = Path(tempfile.mkdtemp(prefix="kos-live-shim-"))
        self.addCleanup(shutil.rmtree, str(tmp), True)
        proc = _run_script(tmp / "does-not-exist.py")
        self.assertEqual(proc.returncode, 2)
        self.assertIsNotNone(_forwarder_failure("kos-seat-preflight.py", proc))

    def test_seat_preflight_state_source_unavailable_exit_three_fails(self) -> None:
        script = self._fake_forwarder(
            "import sys\n"
            "print('kos-seat-preflight.py: 状态源不可用（forwarder 解析失败）',"
            " file=sys.stderr)\n"
            "sys.exit(3)\n")
        proc = _run_script(script)
        self.assertIsNotNone(_forwarder_failure("kos-seat-preflight.py", proc))

    def test_exit_two_is_not_accepted_for_other_tools(self) -> None:
        # Only seat-preflight has a documented exit-2 business outcome.
        script = self._fake_forwarder(
            "import sys\nprint('FREE=0/3')\nsys.exit(2)\n")
        proc = _run_script(script)
        self.assertIsNotNone(_forwarder_failure("kos-board.py", proc))
        self.assertIsNotNone(_forwarder_failure("kos-pm-poll.py", proc))


if __name__ == "__main__":
    unittest.main()
