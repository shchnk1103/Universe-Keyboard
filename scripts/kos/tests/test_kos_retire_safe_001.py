#!/usr/bin/env python3
"""KOS-RETIRE-SAFE-001: lossless retirement has to be provable, not asserted.

Every case builds a throw-away KOS root and git repo inside a temporary
directory. The live KOS home tree is never touched: no test may resolve
outside its own fixture.
"""
from __future__ import annotations

import hashlib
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


class SafeRetireFixture(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-retire-safe-001-")
        root = Path(self._tmp.name).resolve()
        self.kos = root / "kos"
        self.kos.mkdir()
        (self.kos / "KOS-ROLES-001").mkdir()
        (self.kos / "KOS-ROLES-001" / "BOARD.md").write_text(BOARD_HEADER, encoding="utf-8")
        self.acks: dict = {}
        self._write_acks()
        self.archive = root / "archive"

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
        result = subprocess.run(
            ["git", "-C", str(self.repo),
             "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", *args],
            capture_output=True, text=True)
        if result.returncode != 0:
            raise AssertionError("git %s failed: %s" % (args, result.stderr))
        return result

    def _write_acks(self):
        (self.kos / "REPORT_ACK.json").write_text(
            json.dumps({"acked": self.acks}, ensure_ascii=False, indent=1), encoding="utf-8")

    def make_task(self, name, report_text="DONE\nworker\n", ack=True,
                  branch="main", metadata=True):
        task = self.kos / name
        (task / "reports").mkdir(parents=True)
        if metadata:
            (task / "CURRENT.json").write_text(
                json.dumps({"task_id": name, "branch": branch}), encoding="utf-8")
        report = task / "reports" / "code-r1.md"
        report.write_text(report_text, encoding="utf-8")
        if ack:
            self.acks["%s/reports/code-r1.md" % name] = {
                "sha256": hashlib.sha256(report.read_bytes()).hexdigest(),
                "acked_at": "2026-12-06T00:00:00+0800",
            }
            self._write_acks()
        return task

    def plan(self, *extra):
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo), "plan", "--json", *extra)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return json.loads(result.stdout)

    def row(self, payload, task):
        return next(item for item in payload["tasks"] if item["task"] == task)


class PlanGuardTests(SafeRetireFixture):
    def test_closed_task_is_stageable(self):
        self.make_task("KOS-READY-001")
        payload = self.plan()
        self.assertEqual(self.row(payload, "KOS-READY-001")["status"], "STAGE")

    def test_unmerged_branch_blocks(self):
        self.git("checkout", "-q", "-b", "feature/open")
        (self.repo / "wip.txt").write_text("wip\n", encoding="utf-8")
        self.git("add", "wip.txt")
        self.git("commit", "-q", "-m", "wip")
        self.make_task("KOS-UNMERGED-001", branch="feature/open")
        payload = self.plan()
        row = self.row(payload, "KOS-UNMERGED-001")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("unmerged branch" in reason for reason in row["reasons"]))

    def test_live_worktree_blocks(self):
        task = self.make_task("KOS-WORKTREE-001")
        (task / "worktree").mkdir()
        self.assertEqual(self.row(self.plan(), "KOS-WORKTREE-001")["status"], "KEEP")

    def test_busy_board_blocks(self):
        self.make_task("KOS-BUSY-001")
        (self.kos / "KOS-ROLES-001" / "BOARD.md").write_text(
            BOARD_HEADER + "| Lucy | 工作中 | KOS-BUSY-001 | t | c |\n", encoding="utf-8")
        row = self.row(self.plan(), "KOS-BUSY-001")
        self.assertEqual(row["status"], "KEEP")
        self.assertIn("active board claim", row["reasons"])

    def test_pending_handoff_board_state_blocks(self):
        self.make_task("KOS-PENDING-001")
        (self.kos / "KOS-ROLES-001" / "BOARD.md").write_text(
            BOARD_HEADER + "| Lucy | 待转达 | KOS-PENDING-001 | t | c |\n", encoding="utf-8")
        self.assertEqual(self.row(self.plan(), "KOS-PENDING-001")["status"], "KEEP")

    def test_non_terminal_report_blocks(self):
        self.make_task("KOS-DRAFT-001", report_text="## Work log\nnot finished\n")
        row = self.row(self.plan(), "KOS-DRAFT-001")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("non-terminal report" in reason for reason in row["reasons"]))

    def test_failing_terminal_report_blocks(self):
        self.make_task("KOS-FAILED-001", report_text="BLOCKED\nworker\n")
        self.assertEqual(self.row(self.plan(), "KOS-FAILED-001")["status"], "KEEP")

    def test_acked_evidence_hash_must_match(self):
        task = self.make_task("KOS-ACKED-001")
        (task / "reports" / "code-r1.md").write_text("DONE\nworker\nedited\n", encoding="utf-8")
        row = self.row(self.plan(), "KOS-ACKED-001")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("changed since ack" in reason for reason in row["reasons"]))

    def test_unacked_report_blocks(self):
        self.make_task("KOS-UNACKED-001", ack=False)
        self.assertEqual(self.row(self.plan(), "KOS-UNACKED-001")["status"], "KEEP")

    def test_unusable_ack_ledger_blocks_everything(self):
        self.make_task("KOS-READY-002")
        (self.kos / "REPORT_ACK.json").write_text("{not json", encoding="utf-8")
        row = self.row(self.plan(), "KOS-READY-002")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("REPORT_ACK" in reason for reason in row["reasons"]))

    def test_protected_prefixes_block(self):
        for name in ("preserve-legacy-001", "backup-2026", "local-notes", "release-105"):
            with self.subTest(name=name):
                self.make_task(name)
                self.assertEqual(self.row(self.plan(), name)["status"], "KEEP")

    def test_protected_system_directories_are_not_rows(self):
        (self.kos / "_cache").mkdir()
        (self.kos / "tools").mkdir()
        payload = self.plan()
        names = [row["task"] for row in payload["tasks"]]
        self.assertNotIn("_cache", names)
        self.assertNotIn("KOS-ROLES-001", names)

    def test_nested_git_blocks(self):
        task = self.make_task("KOS-NESTED-001")
        (task / "vendor" / "repo").mkdir(parents=True)
        (task / "vendor" / "repo" / ".git").mkdir()
        row = self.row(self.plan(), "KOS-NESTED-001")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("nested .git" in reason for reason in row["reasons"]))

    def test_missing_branch_metadata_blocks(self):
        self.make_task("KOS-NO-META-001", metadata=False)
        row = self.row(self.plan(), "KOS-NO-META-001")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("branch metadata" in reason for reason in row["reasons"]))

    def test_absent_branch_ref_is_unprovable_and_blocks(self):
        self.make_task("KOS-GONE-REF-001", branch="deleted/feature")
        row = self.row(self.plan(), "KOS-GONE-REF-001")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("branch ref absent" in reason for reason in row["reasons"]))

    def test_derived_without_parent_blocks(self):
        self.make_task("KOS-DERIVED-001-QC")
        row = self.row(self.plan(), "KOS-DERIVED-001-QC")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("derived" in reason for reason in row["reasons"]))

    def test_fake_parent_receipt_cannot_unblock_derived_task(self):
        self.make_task("KOS-FAKE-RECEIPT-001-QC")
        parent = self.kos / "KOS-FAKE-RECEIPT-001"
        parent.mkdir()
        (parent / "RECEIPT.json").write_text("{}", encoding="utf-8")
        row = self.row(self.plan("--task", "KOS-FAKE-RECEIPT-001-QC"),
                       "KOS-FAKE-RECEIPT-001-QC")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("derived" in reason for reason in row["reasons"]))

    def test_derived_follows_staged_parent(self):
        self.make_task("KOS-PAIR-001")
        self.make_task("KOS-PAIR-001-QC")
        payload = self.plan()
        self.assertEqual(self.row(payload, "KOS-PAIR-001")["status"], "STAGE")
        self.assertEqual(self.row(payload, "KOS-PAIR-001-QC")["status"], "STAGE")

    def test_derived_staging_can_be_disabled(self):
        self.make_task("KOS-PAIR-002")
        self.make_task("KOS-PAIR-002-REV2")
        payload = self.plan("--no-derived")
        self.assertEqual(self.row(payload, "KOS-PAIR-002")["status"], "STAGE")
        self.assertEqual(self.row(payload, "KOS-PAIR-002-REV2")["status"], "KEEP")

    def test_broken_symlink_blocks(self):
        task = self.make_task("KOS-LINK-001")
        os.symlink("/nonexistent/target", str(task / "dangling"))
        row = self.row(self.plan(), "KOS-LINK-001")
        self.assertEqual(row["status"], "KEEP")
        self.assertTrue(any("broken symlink" in reason for reason in row["reasons"]))

    def test_plan_writes_nothing(self):
        self.make_task("KOS-WRITE-001")
        before = sorted(str(p) for p in self.kos.rglob("*"))
        self.plan()
        after = sorted(str(p) for p in self.kos.rglob("*"))
        self.assertEqual(before, after, "plan must be read-only")


class StageRoundTripTests(SafeRetireFixture):
    def _rich_task(self):
        task = self.make_task("KOS-RICH-001")
        (task / "evidence" / "nested").mkdir(parents=True)
        (task / "evidence" / "nested" / "报告.md").write_text("中文内容\n", encoding="utf-8")
        (task / "evidence" / "blob.bin").write_bytes(bytes(range(256)) * 4)
        (task / "evidence" / "empty.txt").write_text("", encoding="utf-8")
        os.symlink("../reports/code-r1.md", str(task / "evidence" / "report-link"))
        return task

    def test_stage_round_trip_is_byte_identical(self):
        self._rich_task()
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo),
                          "stage", "KOS-RICH-001", "--archive-dir", str(self.archive))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("STAGED: KOS-RICH-001", result.stdout)

        target = self.archive / "KOS-RICH-001"
        self.assertTrue((target / "archive.tar").is_file())
        self.assertTrue((target / "receipt.jsonl").is_file())
        self.assertTrue((target / "receipt.md").is_file())
        manifest = json.loads((target / "manifest.json").read_text(encoding="utf-8"))
        paths = {entry["path"]: entry for entry in manifest["entries"]}
        self.assertIn("evidence/nested/报告.md", paths)
        self.assertEqual(paths["evidence/blob.bin"]["size"], 1024)
        self.assertEqual(paths["evidence/report-link"]["type"], "symlink")
        self.assertEqual(paths["evidence/report-link"]["target"], "../reports/code-r1.md")
        self.assertEqual(paths["evidence/empty.txt"]["size"], 0)

    def test_verify_passes_on_intact_archive(self):
        self._rich_task()
        run_tool("--root", str(self.kos), "--repo", str(self.repo),
                 "stage", "KOS-RICH-001", "--archive-dir", str(self.archive))
        result = run_tool("verify", "KOS-RICH-001", "--archive-dir", str(self.archive))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("VERIFIED", result.stdout)

    def test_verify_fails_after_single_byte_corruption(self):
        self._rich_task()
        run_tool("--root", str(self.kos), "--repo", str(self.repo),
                 "stage", "KOS-RICH-001", "--archive-dir", str(self.archive))
        archive = self.archive / "KOS-RICH-001" / "archive.tar"
        data = bytearray(archive.read_bytes())
        # Flip one byte inside the payload, far from any header.
        data[len(data) // 2] ^= 0xFF
        archive.write_bytes(bytes(data))
        result = run_tool("verify", "KOS-RICH-001", "--archive-dir", str(self.archive))
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("VERIFIED", result.stdout)

    def test_verify_rejects_tampered_receipt_fields(self):
        self._rich_task()
        staged = run_tool("--root", str(self.kos), "--repo", str(self.repo),
                          "stage", "KOS-RICH-001", "--archive-dir", str(self.archive))
        self.assertEqual(staged.returncode, 0, staged.stdout + staged.stderr)
        receipt = self.archive / "KOS-RICH-001" / "receipt.jsonl"
        original = json.loads(receipt.read_text(encoding="utf-8").splitlines()[-1])
        mutations = {
            "task": "KOS-OTHER-001",
            "archive_sha256": "0" * 64,
            "manifest_sha256": "1" * 64,
            "entry_count": original["entry_count"] + 1,
        }
        for field, value in mutations.items():
            with self.subTest(field=field):
                receipt.write_text(json.dumps({**original, field: value}) + "\n", encoding="utf-8")
                result = run_tool("verify", "KOS-RICH-001", "--archive-dir", str(self.archive))
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("VERIFIED", result.stdout)
        receipt.write_text(json.dumps(original) + "\n", encoding="utf-8")

    def test_stage_refuses_a_guarded_task(self):
        self.make_task("KOS-GUARDED-002", report_text="BLOCKED\nworker\n")
        result = run_tool("--root", str(self.kos), "--repo", str(self.repo),
                          "stage", "KOS-GUARDED-002", "--archive-dir", str(self.archive))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.archive / "KOS-GUARDED-002" / "receipt.jsonl").exists(),
                         "a refused stage must not write a success receipt")

    def test_stage_never_deletes_the_source(self):
        task = self._rich_task()
        run_tool("--root", str(self.kos), "--repo", str(self.repo),
                 "stage", "KOS-RICH-001", "--archive-dir", str(self.archive))
        self.assertTrue(task.is_dir(), "stage must never remove the original directory")
        self.assertTrue((task / "reports" / "code-r1.md").is_file())


class LiveRootReadOnlyTests(unittest.TestCase):
    """The real KOS root is only ever planned, never staged or deleted."""

    def test_plan_only_on_live_root(self):
        kos_home = Path(os.environ.get("KOS_HOME", str(Path.home() / (".kos" + "-work"))))
        live = kos_home / os.environ.get("KOS_PROJECT", "Universe-Keyboard")
        if not live.is_dir():
            self.skipTest("live KOS root not present")
        result = run_tool("--root", str(live), "plan", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertIn("tasks", payload)
        self.assertEqual(sum(1 for row in payload["tasks"] if row["status"] == "STAGE"), 0,
                         "live root must not have stageable directories without review")


if __name__ == "__main__":
    unittest.main()
