#!/usr/bin/env python3
"""KOS-TASK-DIR-RETIRE-001 tests: safe retirement of merged task directories.

Every case runs against an isolated fixture KOS root inside a TemporaryDirectory:
the live KOS home tree is never touched. A tiny local git repo provides the
branch guards; no network, no real repo state.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).resolve().parents[1] / "kos-retire-task-dirs.py"
PY = sys.executable
BOARD_HEADER = (
    "# 岗位牌子\n"
    "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n"
    "|---|---|---|---|---|\n"
)


def run_tool(*args, env=None):
    base = dict(os.environ)
    base.pop("KOS_TASK_ID", None)
    base.update(env or {})
    return subprocess.run([PY, "-B", str(TOOL), *args],
                          capture_output=True, text=True, env=base)


class RetireFixture(unittest.TestCase):
    """A fixture KOS root: ack ledger, board, one task, one git repo."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-retire-001-")
        root = Path(self._tmp.name).resolve()
        self.kos = root / "kos"
        self.kos.mkdir()
        (self.kos / "KOS-ROLES-001").mkdir()
        (self.kos / "KOS-ROLES-001" / "BOARD.md").write_text(
            BOARD_HEADER, encoding="utf-8")
        self.acks = {}
        self._write_acks()

        self.repo = root / "repo"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main")
        (self.repo / "seed.txt").write_text("seed\n", encoding="utf-8")
        self.git("add", "seed.txt")
        self.git("commit", "-q", "-m", "seed")
        main_sha = self.git("rev-parse", "HEAD").stdout.strip()
        self.git("update-ref", "refs/remotes/origin/main", main_sha)

    def tearDown(self):
        self._tmp.cleanup()

    def git(self, *args):
        r = subprocess.run(
            ["git", "-C", str(self.repo),
             "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
             *args],
            capture_output=True, text=True)
        if r.returncode != 0:
            raise AssertionError("git %s failed: %s" % (args, r.stderr))
        return r

    def _write_acks(self):
        (self.kos / "REPORT_ACK.json").write_text(
            json.dumps({"acked": self.acks}, ensure_ascii=False, indent=1),
            encoding="utf-8")

    def make_task(self, name, report_text="DONE\nworker\n", ack=True,
                  branch="main", metadata=True):
        task = self.kos / name
        (task / "reports").mkdir(parents=True)
        # Branch metadata is part of the retirement contract: a task without it
        # is kept (fail closed), so the happy-path fixture records a merged branch.
        if metadata:
            (task / "CURRENT.json").write_text(
                json.dumps({"task_id": name, "branch": branch}), encoding="utf-8")
        report = task / "reports" / "code-r1.md"
        report.write_text(report_text, encoding="utf-8")
        if ack:
            self.acks["%s/reports/code-r1.md" % name] = {
                "sha256": hashlib.sha256(report.read_bytes()).hexdigest(),
                "acked_at": "2026-12-04T00:00:00+0800",
            }
            self._write_acks()
        return task

    def plan(self, *extra, env=None):
        r = run_tool("--kos-root", str(self.kos), "--repo", str(self.repo),
                     *extra, env=env)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return json.loads(r.stdout)


class HappyPathTests(RetireFixture):
    def test_dry_run_is_the_default_and_deletes_nothing(self):
        task = self.make_task("KOS-ELIGIBLE-001")
        payload = self.plan("--json")
        self.assertEqual(payload["apply"], False)
        self.assertEqual(payload["removed"], [])
        self.assertTrue(task.is_dir(), "dry run must not delete")

    def test_apply_removes_only_the_eligible_task(self):
        eligible = self.make_task("KOS-ELIGIBLE-001")
        guarded = self.make_task("KOS-GUARDED-001", ack=False)
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], ["KOS-ELIGIBLE-001"])
        self.assertFalse(eligible.exists())
        self.assertTrue(guarded.is_dir())


class ProtectedDirectoryTests(RetireFixture):
    def test_protected_system_directories_are_never_candidates(self):
        for name in ("_cache", "_archive", "KOS-ROLES-001", "tools", "PM-LOG"):
            (self.kos / name).mkdir(exist_ok=True)
        self.make_task("KOS-NEIGHBOUR-001", ack=False)
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], [])
        for name in ("_cache", "_archive", "KOS-ROLES-001", "tools", "PM-LOG"):
            self.assertTrue((self.kos / name).is_dir(), name)
        rows = {row["task"]: row for row in payload["tasks"]}
        self.assertNotIn("KOS-ROLES-001", rows,
                         "the board directory is not a task row at all")
        self.assertNotIn("_cache", rows)


class RefusalTests(RetireFixture):
    def test_live_worktree_is_kept(self):
        task = self.make_task("KOS-WORKTREE-001")
        (task / "worktree").mkdir()
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], [])
        row = payload["tasks"][0]
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("worktree" in r for r in row["reasons"]))
        self.assertTrue(task.is_dir())

    def test_busy_board_claim_is_kept(self):
        task = self.make_task("KOS-BUSY-001")
        board = self.kos / "KOS-ROLES-001" / "BOARD.md"
        board.write_text(BOARD_HEADER + "| Lucy | 工作中 | KOS-BUSY-001 | t | c |\n",
                         encoding="utf-8")
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], [])
        self.assertIn("active board claim", payload["tasks"][0]["reasons"])
        self.assertTrue(task.is_dir())

    def test_unacked_report_is_kept(self):
        task = self.make_task("KOS-UNACKED-001", ack=False)
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], [])
        self.assertIn("unacked report: code-r1.md", payload["tasks"][0]["reasons"])
        self.assertTrue(task.is_dir())

    def test_report_changed_since_ack_is_kept(self):
        task = self.make_task("KOS-DRIFTED-001")
        (task / "reports" / "code-r1.md").write_text(
            "DONE\nworker\n\nedited after ack\n", encoding="utf-8")
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], [])
        self.assertIn("report changed since ack: code-r1.md",
                      payload["tasks"][0]["reasons"])
        self.assertTrue(task.is_dir())

    def test_non_passing_terminal_report_is_kept(self):
        for status in ("STOPPED", "BLOCKED", "FAIL", "CHANGES_REQUESTED", "PARTIAL"):
            with self.subTest(status=status):
                task = self.make_task("KOS-%s-001" % status,
                                      report_text="%s\nworker\n" % status)
                payload = self.plan("--json", "--apply", "--task", task.name)
                self.assertEqual(payload["removed"], [])
                self.assertIn("terminal report not passing",
                              payload["tasks"][0]["reasons"][0])
                self.assertTrue(task.is_dir())

    def test_task_without_reports_is_kept(self):
        task = self.kos / "KOS-SILENT-001"
        task.mkdir()
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], [])
        self.assertIn("no reports", payload["tasks"][0]["reasons"][0])
        self.assertTrue(task.is_dir())

    def test_current_task_is_kept(self):
        task = self.make_task("KOS-CURRENT-001")
        payload = self.plan("--json", "--apply", "--current-task", task.name)
        self.assertEqual(payload["removed"], [])
        self.assertIn("current task", payload["tasks"][0]["reasons"])
        payload = self.plan("--json", "--apply", env={"KOS_TASK_ID": task.name})
        self.assertEqual(payload["removed"], [])
        self.assertTrue(task.is_dir())


class BranchGuardTests(RetireFixture):
    def test_unmerged_branch_in_current_json_is_kept(self):
        self.git("checkout", "-q", "-b", "feature/open")
        (self.repo / "wip.txt").write_text("wip\n", encoding="utf-8")
        self.git("add", "wip.txt")
        self.git("commit", "-q", "-m", "wip")
        task = self.make_task("KOS-UNMERGED-001")
        (task / "CURRENT.json").write_text(
            json.dumps({"task_id": task.name, "branch": "feature/open"}),
            encoding="utf-8")
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], [])
        self.assertIn("unmerged branch: feature/open", payload["tasks"][0]["reasons"])
        self.assertTrue(task.is_dir())

    def test_merged_branch_is_allowed(self):
        task = self.make_task("KOS-MERGED-001")
        (task / "CURRENT.json").write_text(
            json.dumps({"task_id": task.name, "branch": "main"}),
            encoding="utf-8")
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], ["KOS-MERGED-001"])
        self.assertFalse(task.exists())

    def test_missing_local_branch_is_not_a_refusal(self):
        task = self.make_task("KOS-GONE-BRANCH-001")
        (task / "CURRENT.json").write_text(
            json.dumps({"task_id": task.name, "branch": "already/deleted"}),
            encoding="utf-8")
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], ["KOS-GONE-BRANCH-001"])


class SymlinkSafetyTests(RetireFixture):
    def test_symlinked_task_directory_is_skipped_and_target_survives(self):
        outside = self.kos.parent / "outside-task"
        outside.mkdir()
        (outside / "keep.txt").write_text("keep\n", encoding="utf-8")
        os.symlink(str(outside), str(self.kos / "KOS-SYMLINK-001"))
        payload = self.plan("--json", "--apply")
        self.assertEqual(payload["removed"], [])
        self.assertNotIn("KOS-SYMLINK-001",
                         [row["task"] for row in payload["tasks"]])
        self.assertTrue((outside / "keep.txt").is_file())
        self.assertTrue((self.kos / "KOS-SYMLINK-001").is_symlink())

    def test_unsafe_root_is_rejected(self):
        r = run_tool("--kos-root", str(self.kos / "KOS-ROLES-001" / "BOARD.md"))
        self.assertEqual(r.returncode, 2)
        self.assertIn("STOPPED", r.stderr)


class HardenFailClosedTests(RetireFixture):
    """KOS-RETIRE-HARDEN-001: three fail-open defects reported by PF023 code-r1."""

    # 1) --task must filter both evaluation and deletion.
    def test_task_option_limits_evaluation_and_deletion(self):
        selected = self.make_task("KOS-SELECTED-001")
        other = self.make_task("KOS-OTHER-001")
        payload = self.plan("--json", "--apply", "--task", selected.name)
        self.assertEqual(payload["removed"], ["KOS-SELECTED-001"])
        self.assertFalse(selected.exists())
        self.assertTrue(other.is_dir(), "--task must not delete unselected tasks")
        self.assertEqual([row["task"] for row in payload["tasks"]], ["KOS-SELECTED-001"])

    # 2) Every non-idle board state blocks retirement, not just 工作中.
    def test_every_non_idle_board_state_blocks(self):
        board = self.kos / "KOS-ROLES-001" / "BOARD.md"
        for status in ("待转达", "已预占", "忙碌", "WAITING_CI"):
            with self.subTest(status=status):
                task = self.make_task("KOS-STATE-%s-001" % abs(hash(status)))
                board.write_text(
                    BOARD_HEADER + "| Lucy | %s | %s | t | c |\n" % (status, task.name),
                    encoding="utf-8")
                payload = self.plan("--json", "--apply", "--task", task.name)
                self.assertEqual(payload["removed"], [])
                row = payload["tasks"][0]
                self.assertEqual(row["status"], "KEEP", "non-idle state must block")
                self.assertTrue(task.is_dir())

    def test_unreadable_board_blocks_every_candidate(self):
        task = self.make_task("KOS-NO-BOARD-001")
        (self.kos / "KOS-ROLES-001" / "BOARD.md").unlink()
        payload = self.plan("--json", "--apply", "--task", task.name)
        self.assertEqual(payload["removed"], [])
        self.assertEqual(payload["tasks"][0]["status"], "KEEP")
        self.assertTrue(task.is_dir())

    # 3) Missing or malformed branch metadata must fail closed.
    def test_missing_branch_metadata_blocks(self):
        task = self.make_task("KOS-NO-METADATA-001", metadata=False)
        payload = self.plan("--json", "--apply", "--task", task.name)
        self.assertEqual(payload["removed"], [])
        row = payload["tasks"][0]
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("branch metadata" in reason for reason in row["reasons"]))
        self.assertTrue(task.is_dir())

    def test_malformed_branch_metadata_blocks(self):
        task = self.make_task("KOS-BAD-METADATA-001")
        (task / "CURRENT.json").write_text("{not json", encoding="utf-8")
        payload = self.plan("--json", "--apply", "--task", task.name)
        self.assertEqual(payload["removed"], [])
        row = payload["tasks"][0]
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("branch metadata" in reason for reason in row["reasons"]))
        self.assertTrue(task.is_dir())

    def test_metadata_without_branch_field_blocks(self):
        task = self.make_task("KOS-NO-BRANCH-FIELD-001")
        (task / "CURRENT.json").write_text(
            json.dumps({"task_id": task.name, "state": "DONE"}), encoding="utf-8")
        payload = self.plan("--json", "--apply", "--task", task.name)
        self.assertEqual(payload["removed"], [])
        self.assertEqual(payload["tasks"][0]["status"], "KEEP")
        self.assertTrue(task.is_dir())

    def test_git_query_error_blocks(self):
        task = self.make_task("KOS-GIT-ERROR-001")
        not_a_repo = self.kos.parent / "not-a-repo"
        not_a_repo.mkdir()
        r = run_tool("--kos-root", str(self.kos), "--repo", str(not_a_repo),
                     "--apply", "--task", task.name, "--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        payload = json.loads(r.stdout)
        self.assertEqual(payload["removed"], [])
        row = payload["tasks"][0]
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("branch" in reason for reason in row["reasons"]))
        self.assertTrue(task.is_dir())


if __name__ == "__main__":
    unittest.main()
