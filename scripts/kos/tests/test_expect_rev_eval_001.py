#!/usr/bin/env python3
"""KOS-EXPECT-REV-EVAL-001 gap tests: expect_rev optimistic-concurrency behaviors
of kos_current.py dispatch/claim/complete/recover that were previously untested.

These are characterization tests (现状固化): each case asserts behavior that the
current main already exhibits, verified by the KOS-EXPECT-REV-EVAL-001 behavior
matrix in an isolated temp environment. No product change; kos_current.py untouched.
"""
from __future__ import annotations

import concurrent.futures
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(KOS_DIR))


def _run_py(script: str, args: list):
    merged_env = dict(os.environ)
    merged_env["PYTHONDONTWRITEBYTECODE"] = "1"
    return subprocess.run(
        [sys.executable, "-I", "-B", str(KOS_DIR / script), *args],
        capture_output=True,
        text=True,
        env=merged_env,
    )


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


class ExpectRevGapTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.task = self.root / "TASK-E"
        self.pkg1 = _write(self.task / "pkg-v1.md", "# pkg v1\n")
        self.pkg2 = _write(self.task / "pkg-v2.md", "# pkg v2\n")
        self.params1 = _write(self.task / "params-v1.txt", "p1\n")
        self.params2 = _write(self.task / "params-v2.txt", "p2\n")
        self.auth = _write(self.task / "auth.md", "auth\n")

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _read_current(self, task_dir: Path):
        p = task_dir / "CURRENT.json"
        if not p.is_file():
            return None
        return json.loads(p.read_text(encoding="utf-8"))

    def _dispatch(self, task_dir: Path, task_id: str, role: str, pkg: Path, params: Path, auth: Path, expect_rev=None):
        args = [
            "dispatch",
            "--task-dir", str(task_dir),
            "--task-id", task_id,
            "--active-step", "step-1",
            "--role", role,
            "--package-path", str(pkg),
            "--params-path", str(params),
            "--authorization-path", str(auth),
            "--updated-by", "Jack",
        ]
        if expect_rev is not None:
            args.extend(["--expect-rev", str(expect_rev)])
        return _run_py("kos_current.py", args)

    def test_dispatch_absent_current_with_nonzero_expect_rev_conflicts(self) -> None:
        # Gap: the absent-CURRENT guard (expect_rev != 0 -> CONFLICT) was untested.
        r = self._dispatch(self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, 5)
        self.assertEqual(r.returncode, 3)
        self.assertIn("CONFLICT", r.stderr)
        self.assertIn("CURRENT.json absent", r.stderr)
        self.assertIsNone(self._read_current(self.task))

    def test_dispatch_stale_rev_conflicts_and_current_unchanged(self) -> None:
        # Gap: direct stale-rev dispatch (rc=3 CONFLICT, CURRENT.json untouched) was
        # only implied by the concurrent-dispatch [0,3] assertion, never asserted.
        self.assertEqual(self._dispatch(self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, 0).returncode, 0)
        before = self._read_current(self.task)
        self.assertEqual(before["revision"], 1)

        r = self._dispatch(self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, 0)
        self.assertEqual(r.returncode, 3)
        self.assertIn("CONFLICT", r.stderr)
        self.assertIn("revision=1 != expect_rev=0", r.stderr)
        self.assertEqual(self._read_current(self.task), before)

        # Rev ahead of current also conflicts.
        r = self._dispatch(self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, 9)
        self.assertEqual(r.returncode, 3)
        self.assertIn("CONFLICT", r.stderr)
        self.assertEqual(self._read_current(self.task), before)

    def test_dispatch_bumped_rev_reregister_succeeds_after_conflict(self) -> None:
        # Gap: the past-session recovery scenario (CONFLICT -> re-register with the
        # current revision) was never tested end to end.
        self.assertEqual(self._dispatch(self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, 0).returncode, 0)
        self.assertEqual(
            self._dispatch(self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, 0).returncode, 3)
        r = self._dispatch(self.task, "TASK-E", "Pete", self.pkg2, self.params2, self.auth, 1)
        self.assertEqual(r.returncode, 0, r.stderr)
        cur = self._read_current(self.task)
        self.assertEqual(cur["revision"], 2)
        self.assertEqual(cur["package_path"], str(self.pkg2.resolve()))
        self.assertEqual(cur["prev_entry"]["package_path"], str(self.pkg1.resolve()))

    def test_concurrent_double_dispatch_second_fails_with_conflict_message(self) -> None:
        # Gap: concurrency was covered by sorted codes [0, 3] without asserting the
        # loser's stderr actually says CONFLICT, and without checking winner revision.
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            f1 = pool.submit(self._dispatch, self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, 0)
            f2 = pool.submit(self._dispatch, self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, 0)
            r1, r2 = f1.result(), f2.result()
        codes = sorted([r1.returncode, r2.returncode])
        self.assertEqual(codes, [0, 3])
        loser = r1 if r1.returncode == 3 else r2
        winner = r1 if r1.returncode == 0 else r2
        self.assertIn("CONFLICT", loser.stderr)
        self.assertEqual(json.loads(winner.stdout)["revision"], 1)
        self.assertEqual(self._read_current(self.task)["revision"], 1)
        self.assertEqual(self._read_current(self.task)["state"], "READY_TO_DISPATCH")

    def test_dispatch_omitted_expect_rev_defaults_to_zero(self) -> None:
        # Gap: the omitted-flag default (dispatch: --expect-rev default=0) was never
        # exercised: succeeds on absent CURRENT.json, conflicts once revision >= 1.
        r = self._dispatch(self.task, "TASK-E", "Pete", self.pkg1, self.params1, self.auth, None)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self._read_current(self.task)["revision"], 1)

        r = self._dispatch(self.task, "TASK-E", "Pete", self.pkg2, self.params2, self.auth, None)
        self.assertEqual(r.returncode, 3)
        self.assertIn("CONFLICT", r.stderr)
        self.assertIn("revision=1 != expect_rev=0", r.stderr)

    def test_claim_stale_rev_conflicts(self) -> None:
        # Gap: claim's expect_rev CONFLICT path (rc=3) was untested; existing claims
        # always omitted --expect-rev (default None = no revision check).
        self.assertEqual(self._dispatch(self.task, "TASK-E", "Lucy", self.pkg1, self.params1, self.auth, 0).returncode, 0)

        r = _run_py("kos_current.py", [
            "claim", "--task-dir", str(self.task), "--role", "Lucy",
            "--claimed-by", "Lucy (stale-rev)", "--expect-rev", "0",
        ])
        self.assertEqual(r.returncode, 3)
        self.assertIn("CONFLICT", r.stderr)
        cur = self._read_current(self.task)
        self.assertEqual(cur["revision"], 1)
        self.assertEqual(cur["state"], "READY_TO_DISPATCH")

        r = _run_py("kos_current.py", [
            "claim", "--task-dir", str(self.task), "--role", "Lucy",
            "--claimed-by", "Lucy (ok)", "--expect-rev", "1",
        ])
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self._read_current(self.task)["revision"], 2)

    def test_finish_claimed_stale_rev_conflicts(self) -> None:
        # Gap: complete/upgrade/recover stale-rev CONFLICT (rc=3) were untested;
        # existing tests only used correct revisions or hit claim_id DENIED (rc=4).
        self.assertEqual(self._dispatch(self.task, "TASK-E", "Lucy", self.pkg1, self.params1, self.auth, 0).returncode, 0)
        r = _run_py("kos_current.py", [
            "claim", "--task-dir", str(self.task), "--role", "Lucy", "--claimed-by", "Lucy (Test)",
        ])
        self.assertEqual(r.returncode, 0, r.stderr)
        cid = json.loads(r.stdout)["claim_id"]
        # claim bumped revision to 2

        for sub in ("complete", "upgrade"):
            r = _run_py("kos_current.py", [
                sub, "--task-dir", str(self.task), "--expect-rev", "1",
                "--claim-id", cid, "--updated-by", "Lucy (Test)",
            ])
            self.assertEqual(r.returncode, 3, sub)
            self.assertIn("CONFLICT", r.stderr)

        r = _run_py("kos_current.py", [
            "recover", "--task-dir", str(self.task), "--expect-rev", "1",
            "--updated-by", "Jack", "--resume-from-report", str(self.task / "rep.md"), "--recover",
        ])
        self.assertEqual(r.returncode, 3)
        self.assertIn("CONFLICT", r.stderr)

        # Stale attempts never mutated the entry.
        cur = self._read_current(self.task)
        self.assertEqual(cur["revision"], 2)
        self.assertEqual(cur["state"], "CLAIMED")
        self.assertEqual(cur["claim_id"], cid)


if __name__ == "__main__":
    unittest.main()
