#!/usr/bin/env python3
"""KOS-CLEANUP-AUTO-001: purge mode keeps every hard guard and only relaxes
bookkeeping requirements that legacy completed tasks cannot satisfy.

Every case builds a throw-away KOS root and git repo in a temporary directory;
the live KOS home tree is never touched.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).resolve().parents[1] / "kos-retire-safe.py"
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


class CleanupAutoFixture(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-cleanup-auto-001-")
        root = Path(self._tmp.name).resolve()
        self.kos = root / "kos"
        self.kos.mkdir()
        (self.kos / "KOS-ROLES-001").mkdir()
        (self.kos / "KOS-ROLES-001" / "BOARD.md").write_text(BOARD_HEADER, encoding="utf-8")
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
        return subprocess.run(["git", "-C", str(self.repo), *args],
                              capture_output=True, text=True, check=False)

    def board(self, rows):
        lines = [BOARD_HEADER]
        for name, status, task in rows:
            lines.append("| %s | %s | %s | 2026-12-07 | - |\n" % (name, status, task))
        (self.kos / "KOS-ROLES-001" / "BOARD.md").write_text("".join(lines), encoding="utf-8")

    def legacy(self, name):
        task = self.kos / name
        task.mkdir()
        (task / "reports").mkdir()
        return task

    def test_purge_accepts_legacy_directory_without_bookkeeping(self):
        self.legacy("LEGACY-NO-METADATA-001")
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PURGE LEGACY-NO-METADATA-001", result.stdout)

    def test_purge_keeps_active_board_claim(self):
        self.board([("Cole", "工作中", "ACTIVE-TASK-001")])
        self.legacy("ACTIVE-TASK-001")
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge")
        self.assertIn("KEEP  ACTIVE-TASK-001", result.stdout)
        self.assertIn("active board claim", result.stdout)

    def test_purge_keeps_live_worktree(self):
        task = self.legacy("LIVE-WORKTREE-001")
        (task / "worktree").mkdir()
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge")
        self.assertIn("live worktree", result.stdout)

    def test_purge_keeps_unmerged_branch_from_current_json(self):
        self.git("checkout", "-q", "-b", "feat/unmerged")
        (self.repo / "work.txt").write_text("work\n", encoding="utf-8")
        self.git("add", "work.txt")
        self.git("commit", "-q", "-m", "unmerged work")
        self.git("checkout", "-q", "main")
        task = self.legacy("UNMERGED-BRANCH-001")
        (task / "CURRENT.json").write_text(
            json.dumps({"branch": "feat/unmerged"}), encoding="utf-8")
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        row = {r["task"]: r for r in json.loads(result.stdout)["tasks"]}["UNMERGED-BRANCH-001"]
        self.assertEqual(row["status"], "KEEP", row)
        self.assertTrue(
            any("unmerged branch" in reason or "branch state unprovable" in reason
                for reason in row["reasons"]),
            row["reasons"])

    def test_purge_skips_protected_names_and_prefixes(self):
        for name in ("_cache", ".rime-vendor-cache", "tools", "preserve-old",
                     "backup-x", "local-y", "release-z", "KOS-ROLES-001"):
            path = self.kos / name
            path.mkdir(exist_ok=True)
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge",
                          "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        names = {row["task"] for row in payload["tasks"]}
        for protected in ("_cache", ".rime-vendor-cache", "tools", "preserve-old",
                          "backup-x", "local-y", "release-z", "KOS-ROLES-001"):
            self.assertNotIn(protected, names)

    def test_purge_keeps_nested_git(self):
        task = self.legacy("NESTED-GIT-001")
        (task / ".git").mkdir()
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge")
        self.assertIn("nested .git", result.stdout)


    def test_purge_excludes_kos_cleanup_001_even_when_named(self):
        protected = self.kos / "KOS-CLEANUP-001"
        protected.mkdir()
        (protected / "reports").mkdir()
        dry = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge", "--json")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        payload = json.loads(dry.stdout)
        self.assertNotIn("KOS-CLEANUP-001", {row["task"] for row in payload["tasks"]})
        self.assertEqual(payload["ready"], 0)
        applied = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge",
                           "--task", "KOS-CLEANUP-001", "--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertTrue(protected.is_dir(), "KOS-CLEANUP-001 must survive --apply")

    def test_purge_json_status_uses_keep_for_blocked_rows(self):
        self.legacy("STATUS-READY-001")
        self.board([("Cole", "工作中", "STATUS-KEEP-001")])
        self.legacy("STATUS-KEEP-001")
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = {row["task"]: row["status"] for row in json.loads(result.stdout)["tasks"]}
        self.assertEqual(rows["STATUS-READY-001"], "PURGE_READY")
        self.assertEqual(rows["STATUS-KEEP-001"], "KEEP")


    def test_purge_keeps_git_uncertainty_instead_of_failing_open(self):
        """A named branch whose merge state cannot be proven must KEEP.

        This is the CI failure class: `branch_unmerged` can return an error on
        a platform-specific git version, and purge must not read that as
        "safe to delete".
        """
        task = self.legacy("GIT-UNPROVABLE-001")
        (task / "CURRENT.json").write_text(
            json.dumps({"branch": "feat/unprovable"}), encoding="utf-8")
        # Point --repo at a directory that is not a git repository: every git
        # query fails, so the branch state is unprovable on every platform.
        not_a_repo = Path(self._tmp.name) / "not-a-repo"
        not_a_repo.mkdir()
        result = run_tool("--root", str(self.kos), "--repo", str(not_a_repo),
                          "purge", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        row = {r["task"]: r for r in json.loads(result.stdout)["tasks"]}["GIT-UNPROVABLE-001"]
        self.assertEqual(row["status"], "KEEP", row)
        self.assertTrue(
            any("branch state unprovable" in reason or "unmerged branch" in reason
                for reason in row["reasons"]),
            row["reasons"])


    def test_purge_allows_readable_current_json_without_branch_field(self):
        """No branch declaration means no merge proof is owed.

        quality-r3 F1: a readable CURRENT.json that simply has no branch key
        must not be treated like an unprovable branch.
        """
        task = self.legacy("NO-BRANCH-FIELD-001")
        (task / "CURRENT.json").write_text(
            json.dumps({"task_id": "NO-BRANCH-FIELD-001", "state": "DONE"}), encoding="utf-8")
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        row = {r["task"]: r for r in json.loads(result.stdout)["tasks"]}["NO-BRANCH-FIELD-001"]
        self.assertEqual(row["status"], "PURGE_READY", row)

    def test_purge_keeps_malformed_branch_metadata(self):
        """A branch key with a malformed value is still unprovable -> KEEP."""
        task = self.legacy("MALFORMED-BRANCH-001")
        (task / "CURRENT.json").write_text(
            json.dumps({"branch": ["ok", 7]}), encoding="utf-8")
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        row = {r["task"]: r for r in json.loads(result.stdout)["tasks"]}["MALFORMED-BRANCH-001"]
        self.assertEqual(row["status"], "KEEP", row)

    def test_purge_dry_run_deletes_nothing_and_apply_deletes_only_ready(self):
        self.legacy("READY-ONE-001")
        self.legacy("READY-TWO-001")
        self.board([("Cole", "工作中", "KEEP-ME-001")])
        self.legacy("KEEP-ME-001")
        dry = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        for name in ("READY-ONE-001", "READY-TWO-001"):
            self.assertTrue((self.kos / name).is_dir(), "dry-run must not delete")
        applied = run_tool("--root", str(self.kos), "--repo", str(self.repo), "purge",
                           "--apply")
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertFalse((self.kos / "READY-ONE-001").exists())
        self.assertFalse((self.kos / "READY-TWO-001").exists())
        self.assertTrue((self.kos / "KEEP-ME-001").is_dir())


if __name__ == "__main__":
    unittest.main()
