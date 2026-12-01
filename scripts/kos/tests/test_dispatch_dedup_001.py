#!/usr/bin/env python3
"""KOS-DISPATCH-DEDUP-001: hard gate against registering the same task twice.

Problem ledger: the same task id was dispatched repeatedly (Human kept saying
"don't dispatch twice") and nothing refused the second registration. This
gate lives in ``kos_current.py dispatch``: before writing a new CURRENT.json,
scan the KOS work root for another task dir that already carries the same
task id in a live state (READY_TO_DISPATCH, or claimed_by set) and refuse.

Scope: duplicates *across task dirs*. Re-registering inside the same task
dir is the deliberate supersede / recovery path already guarded by
--expect-rev, so that path must keep working.

All fixtures live under a temporary KOS_HOME; the live ledger is never read.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent

DEDUP_EXIT = 10


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def _run_py(args: list[str], env: dict[str, str] | None = None):
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    if env:
        merged.update(env)
    return subprocess.run(
        [sys.executable, "-I", "-B", str(KOS_DIR / "kos_current.py"), *args],
        capture_output=True,
        text=True,
        env=merged,
    )


class DispatchDedupTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        # KOS_HOME doubles as the work root the gate scans; task dirs are its
        # immediate children, mirroring the real ~/.kos-work/<project>/ layout.
        self.home = self.root / "kos-home"
        self.home.mkdir()
        self._saved_env = {k: os.environ.get(k) for k in ("KOS_HOME", "KOS_WORK_ROOT")}
        os.environ["KOS_HOME"] = str(self.home)
        os.environ.pop("KOS_WORK_ROOT", None)

    def tearDown(self) -> None:
        for key, value in self._saved_env.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        self.tmp.cleanup()

    def _inputs(self, task_dir: Path, tag: str) -> dict[str, Path]:
        return {
            "pkg": _write(task_dir / f"pkg-{tag}.md", f"# package {tag}\n"),
            "params": _write(task_dir / f"params-{tag}.txt", f"params {tag}\n"),
            "auth": _write(task_dir / f"auth-{tag}.md", f"auth {tag}\n"),
        }

    def _dispatch(self, task_dir: Path, task_id: str, inputs: dict[str, Path],
                  expect_rev: int = 0, role: str = "Pete"):
        return _run_py([
            "dispatch",
            "--task-dir", str(task_dir),
            "--task-id", task_id,
            "--active-step", "step-1",
            "--role", role,
            "--package-path", str(inputs["pkg"]),
            "--params-path", str(inputs["params"]),
            "--authorization-path", str(inputs["auth"]),
            "--updated-by", "Jack",
            "--expect-rev", str(expect_rev),
        ])

    def _claim(self, task_dir: Path, role: str, name: str):
        return _run_py([
            "claim", "--task-dir", str(task_dir), "--role", role,
            "--claimed-by", name,
        ])

    def test_second_registration_in_other_dir_is_refused(self) -> None:
        task_id = "KOS-DEDUP-001"
        first_dir = self.home / task_id
        second_dir = self.home / f"{task_id}-again"
        self.assertEqual(self._dispatch(first_dir, task_id, self._inputs(first_dir, "v1")).returncode, 0)

        blocked = self._dispatch(second_dir, task_id, self._inputs(second_dir, "v2"))
        self.assertEqual(blocked.returncode, DEDUP_EXIT, blocked.stderr)
        # The failure must name the task, the state and the existing entry.
        self.assertIn("duplicate", blocked.stderr.lower())
        self.assertIn(task_id, blocked.stderr)
        self.assertIn("READY_TO_DISPATCH", blocked.stderr)
        self.assertIn(str(first_dir / "CURRENT.json"), blocked.stderr)
        # Nothing may be written into the refused task dir.
        self.assertFalse((second_dir / "CURRENT.json").exists())

    def test_different_task_ids_are_unaffected(self) -> None:
        dir_a = self.home / "KOS-DEDUP-A-001"
        dir_b = self.home / "KOS-DEDUP-B-001"
        self.assertEqual(self._dispatch(dir_a, "KOS-DEDUP-A-001", self._inputs(dir_a, "a")).returncode, 0)
        other = self._dispatch(dir_b, "KOS-DEDUP-B-001", self._inputs(dir_b, "b"))
        self.assertEqual(other.returncode, 0, other.stderr)
        self.assertTrue((dir_b / "CURRENT.json").exists())

    def test_claimed_task_id_is_refused(self) -> None:
        task_id = "KOS-DEDUP-002"
        first_dir = self.home / task_id
        second_dir = self.home / f"{task_id}-again"
        self.assertEqual(self._dispatch(first_dir, task_id, self._inputs(first_dir, "v1")).returncode, 0)
        self.assertEqual(self._claim(first_dir, "Pete", "Pete (Session1)").returncode, 0)

        blocked = self._dispatch(second_dir, task_id, self._inputs(second_dir, "v2"))
        self.assertEqual(blocked.returncode, DEDUP_EXIT, blocked.stderr)
        self.assertIn("duplicate", blocked.stderr.lower())
        self.assertIn("CLAIMED", blocked.stderr)
        self.assertIn("Pete (Session1)", blocked.stderr)
        self.assertFalse((second_dir / "CURRENT.json").exists())

    def test_same_dir_supersede_still_allowed(self) -> None:
        # A revision refresh inside the same task dir is the deliberate
        # supersede path (prev_entry), not a duplicate dispatch.
        task_id = "KOS-DEDUP-003"
        task_dir = self.home / task_id
        self.assertEqual(self._dispatch(task_dir, task_id, self._inputs(task_dir, "v1")).returncode, 0)
        refreshed = self._dispatch(task_dir, task_id, self._inputs(task_dir, "v2"), expect_rev=1)
        self.assertEqual(refreshed.returncode, 0, refreshed.stderr)
        current = json.loads((task_dir / "CURRENT.json").read_text(encoding="utf-8"))
        self.assertEqual(current["revision"], 2)


if __name__ == "__main__":
    unittest.main()
