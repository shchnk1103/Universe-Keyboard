#!/usr/bin/env python3
"""KOS-SINGLE-ENTRY-PHASE1B-001: final live-import convergence tests.

Phase 1b converts the remaining live tools to exec forwarders.  The guard
proves that no active Python entry under ``tools/`` imports the shared
deployment modules, then executes each forwarder once to catch entry-path
regressions before those modules are removed.
"""
from __future__ import annotations

import os
import subprocess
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


def _run_live(script: str, *args: str) -> subprocess.CompletedProcess[str]:
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    merged.setdefault("UK_REPO", str(REPO))
    merged.pop("KOS_HOME", None)
    return subprocess.run(
        ["/usr/bin/env", "python3", "-I", "-B", str(LIVE_ROOT / script), *args],
        capture_output=True,
        text=True,
        env=merged,
    )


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
                self.assertNotEqual(proc.returncode, 2, proc.stdout + proc.stderr)
                self.assertNotIn("ImportError", proc.stdout + proc.stderr)


class DefaultLiveInvocationRegressionTests(unittest.TestCase):
    """Default live callers must reach live authority while main is behind."""

    def test_default_invocation_does_not_require_uk_repo(self) -> None:
        if not LIVE_ROOT.is_dir():
            self.skipTest("live tools tree unavailable")
        for script in FORWARDER_TARGETS:
            with self.subTest(script=script):
                merged = dict(os.environ)
                merged["PYTHONDONTWRITEBYTECODE"] = "1"
                merged.pop("UK_REPO", None)
                merged.pop("KOS_HOME", None)
                proc = subprocess.run(
                    ["/usr/bin/env", "python3", "-I", "-B",
                     str(LIVE_ROOT / script), *FORWARDER_COMMANDS[script]],
                    capture_output=True,
                    text=True,
                    env=merged,
                )
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertNotIn("usage: kos-board.py", proc.stdout + proc.stderr)


if __name__ == "__main__":
    unittest.main()
