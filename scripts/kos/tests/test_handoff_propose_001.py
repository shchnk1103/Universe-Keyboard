#!/usr/bin/env python3
"""KOS-HANDOFF-PROPOSE-001: worker handoff proposals (propose) regression tests.

PM-frozen design (2026-11-29 21:15 +08): dispatch authority splits into
PROPOSAL blocks (any worker may file) and EXECUTION blocks (PM-only), with a
graded auto-approval whitelist so workers can hand work to each other without
bypassing frozen-input integrity, independence checks, or line planning.

Coverage map (one test per frozen rule):
- filing: propose writes structured NEXT-HANDOFF.json into the worker's task
  dir; proposer identity comes from CURRENT.json claimed_by (never spoofed).
- inbox visibility: kos_handoff.py watch surfaces pending proposals as
  first-class items (text + --json); declined proposals are not surfaced.
- auto-approval whitelist (level <= 2 only, fixed patterns only):
  a) same-reviewer quality rerun after a CHANGES_REQUESTED fix;
  b) diagnose-then-land with a hash-frozen landing plan, same executor
     department, landing executor != diag author.
- hard guards (fail-closed): self-assignee rejected; evidence files must
  exist with matching recorded SHA-256 (unknown hash rejected at filing);
  cross-department / live / deploy / release / level>=3 escalate to the PM;
  declined proposals are recorded (who/why) and cannot be silently re-filed
  for the same next station without new evidence.
- decision 4: kos_handoff.py dispatch gains nothing worker-facing — its CLI
  surface is pinned to the pre-propose flag set.

Stdlib only; Python 3.9 compatible; never touches real ledger paths.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402

HANDOFF = KOS_DIR / "kos_handoff.py"
WATCH = KOS_DIR / "kos_watch.py"

FIXTURE_ROSTER = _kos_pm_next_fixture.FIXTURE_ROSTER

QUALITY_REPORT = """CHANGES_REQUESTED
Maya（Quality Reviewer）
候选落地文件 SHA-256：
- scripts/kos/example.py 1111111111111111111111111111111111111111111111111111111111111111
"""

DIAG_REPORT = """DONE
Lucy（Executor（代码）部门）
诊断后落地计划（冻结）：
## 落地计划
- scripts/kos/example.py SHA-256：2222222222222222222222222222222222222222222222222222222222222222
"""


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def _sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class ProposeCase(unittest.TestCase):
    """Shared fixture: isolated KOS root with one claimed worker task dir."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-handoff-propose-")
        root = Path(self._tmp.name)
        self.kos_root = root / "Universe-Keyboard"
        self.task_dir = self.kos_root / "KOS-PROP-SRC-001"
        self.task_dir.mkdir(parents=True)
        _write(self.task_dir / "CURRENT.json", json.dumps({
            "schema": 2,
            "task_id": "KOS-PROP-SRC-001",
            "revision": 1,
            "state": "CLAIMED",
            "claimed_by": "Ivy",
            "role": "Executor（代码）部门",
        }, ensure_ascii=False))
        self.quality_report = _write(
            self.task_dir / "reports" / "quality-r1.md", QUALITY_REPORT)
        self.diag_report = _write(
            self.task_dir / "reports" / "diag-r1.md", DIAG_REPORT)
        self.fixture = _kos_pm_next_fixture.install(set_roster=True)
        self.roster = self.fixture.roster

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self.fixture)
        self._tmp.cleanup()

    def _run(self, *argv: str) -> subprocess.CompletedProcess:
        env = dict(os.environ)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["KOS_ROSTER"] = str(self.roster)
        env["KOS_PM_NEXT_TOOL"] = str(self.fixture.tool)
        env["HOME"] = self._tmp.name
        return subprocess.run(
            [sys.executable, "-I", "-B", str(HANDOFF), *argv],
            capture_output=True, text=True, env=env)

    def _propose(self, *extra: str) -> subprocess.CompletedProcess:
        return self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Maya（Quality Reviewer）",
            "--level", "2",
            "--purpose", "把修复交回质量复检",
            "--evidence", str(self.quality_report),
            "--evidence-sha", _sha(self.quality_report),
            *extra)

    def _read_proposal(self) -> dict:
        path = self.task_dir / "NEXT-HANDOFF.json"
        self.assertTrue(path.is_file(), "NEXT-HANDOFF.json not filed")
        return json.loads(path.read_text(encoding="utf-8"))


class TestFiling(ProposeCase):
    """决策 1：worker 提交结构化提案，写入其任务目录的 NEXT-HANDOFF.json。"""

    def test_propose_writes_structured_next_handoff(self) -> None:
        proc = self._propose()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertEqual(data["proposer"], "Ivy")
        self.assertEqual(data["task_id"], "KOS-PROP-SRC-001")
        self.assertEqual(data["suggest_task_id"], "KOS-PROP-NEXT-001")
        self.assertEqual(data["next_role"], "Maya（Quality Reviewer）")
        self.assertEqual(data["level"], 2)
        self.assertEqual(data["purpose"], "把修复交回质量复检")
        self.assertEqual(data["evidence"][0]["sha256"], _sha(self.quality_report))
        self.assertEqual(data["target"], "task")
        # 提案本身不授权任何事。
        self.assertEqual(data.get("note"), "提案本身不授权任何事")

    def test_proposer_identity_comes_from_current_json_not_args(self) -> None:
        """Fail-closed: 无 CURRENT.json 或未领牌的任务目录不能提交提案。"""
        unclaimed = self.kos_root / "KOS-PROP-UNCLAIMED-001"
        unclaimed.mkdir(parents=True)
        _write(unclaimed / "CURRENT.json", json.dumps({"claimed_by": None}))
        proc = self._run(
            "propose",
            "--task-dir", str(unclaimed),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Maya（Quality Reviewer）",
            "--level", "2",
            "--purpose", "未领牌不得提案",
            "--evidence", str(self.quality_report),
            "--evidence-sha", _sha(self.quality_report))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)
        self.assertFalse((unclaimed / "NEXT-HANDOFF.json").exists())

    def test_propose_is_first_class_in_pm_watch_inbox(self) -> None:
        """决策 1：提案作为一等公民出现在 PM inbox 读侧（watch）。"""
        proc = self._propose()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        watch = self._run("watch", "--kos-root", str(self.kos_root), "--all")
        self.assertEqual(watch.returncode, 0, watch.stderr)
        self.assertIn("交接提案", watch.stdout)
        self.assertIn("KOS-PROP-SRC-001", watch.stdout)
        self.assertIn("Ivy", watch.stdout)
        watch_json = self._run("watch", "--kos-root", str(self.kos_root),
                               "--all", "--json")
        self.assertEqual(watch_json.returncode, 0, watch_json.stderr)
        payload = json.loads(watch_json.stdout)
        items = [p for p in payload["proposals"] if p["task"] == "KOS-PROP-SRC-001"]
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]["proposer"], "Ivy")
        self.assertEqual(items[0]["next_role"], "Maya（Quality Reviewer）")


class TestAutoApproval(ProposeCase):
    """决策 2：白名单固定模式且仅 level ≤ 2 可由工具自动批准。"""

    def test_rerun_same_reviewer_auto_approved(self) -> None:
        proc = self._propose("--pattern", "rerun")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertTrue(data["auto_approved"])
        self.assertEqual(data["status"], "auto-approved")
        self.assertEqual(data["pattern"], "rerun")

    def test_rerun_different_reviewer_escalates(self) -> None:
        """同审要求失败 ⇒ 不自动批准，升级 PM（fail-closed）。"""
        proc = self._propose("--pattern", "rerun",
                             "--next-role", "Quinn（Quality Reviewer）")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertFalse(data["auto_approved"])
        self.assertNotEqual(data["status"], "auto-approved")
        self.assertTrue(data["escalations"])

    def test_rerun_requires_frozen_candidate_hashes(self) -> None:
        """无冻结候选哈希证据的 rerun 报告 ⇒ 升级 PM。"""
        bare = _write(self.task_dir / "reports" / "quality-r2.md",
                      "CHANGES_REQUESTED\nMaya（Quality Reviewer）\n无哈希\n")
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Maya（Quality Reviewer）",
            "--level", "2",
            "--purpose", "候选哈希未冻结不得自动批准",
            "--pattern", "rerun",
            "--evidence", str(bare),
            "--evidence-sha", _sha(bare))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertFalse(data["auto_approved"])

    def test_diag_land_same_department_different_executor_approved(self) -> None:
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-LAND-001",
            "--next-role", "Cole（Executor（代码）部门）",
            "--level", "2",
            "--purpose", "诊断完成，按冻结落地计划交同部门另一位执行",
            "--pattern", "diag-land",
            "--evidence", str(self.diag_report),
            "--evidence-sha", _sha(self.diag_report))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertTrue(data["auto_approved"])
        self.assertEqual(data["status"], "auto-approved")

    def test_diag_land_lander_is_diag_author_escalates(self) -> None:
        """落地方 == diag 作者 ⇒ 独立性检查不通过，升级 PM。"""
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-LAND-001",
            "--next-role", "Lucy（Executor（代码）部门）",
            "--level", "2",
            "--purpose", "作者自己落地必须升级 PM",
            "--pattern", "diag-land",
            "--evidence", str(self.diag_report),
            "--evidence-sha", _sha(self.diag_report))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertFalse(data["auto_approved"])

    def test_diag_land_missing_landing_plan_escalates(self) -> None:
        bare = _write(self.task_dir / "reports" / "diag-r2.md",
                      "DONE\nLucy（Executor（代码）部门）\n只有结论没有落地计划\n")
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-LAND-001",
            "--next-role", "Cole（Executor（代码）部门）",
            "--level", "2",
            "--purpose", "落地计划不完整不得自动批准",
            "--pattern", "diag-land",
            "--evidence", str(bare),
            "--evidence-sha", _sha(bare))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertFalse(data["auto_approved"])

    def test_level3_always_escalates_even_on_whitelist(self) -> None:
        """level ≥ 3 一律升级 PM（不自动批准），白名单也不例外。"""
        proc = self._propose("--pattern", "rerun", "--level", "3")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertFalse(data["auto_approved"])
        self.assertIn("level>=3", data["escalations"])

    def test_no_pattern_never_auto_approved(self) -> None:
        """无白名单模式：即使同部门、level 2 也只登记不自动批准。"""
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Cole（Executor（代码）部门）",
            "--level", "2",
            "--purpose", "无白名单模式必须由 PM 复核",
            "--evidence", str(self.quality_report),
            "--evidence-sha", _sha(self.quality_report))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertFalse(data["auto_approved"])
        self.assertEqual(data["status"], "proposed")


class TestHardGuards(ProposeCase):
    """决策 3：硬守卫全部 fail-closed。"""

    def test_worker_cannot_be_assignee_of_own_proposal(self) -> None:
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Ivy（Executor（代码）部门）",
            "--level", "2",
            "--purpose", "自己不能被自己的提案指派",
            "--evidence", str(self.quality_report),
            "--evidence-sha", _sha(self.quality_report))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)
        self.assertFalse((self.task_dir / "NEXT-HANDOFF.json").exists())

    def test_missing_evidence_file_rejected_at_filing(self) -> None:
        missing = self.task_dir / "reports" / "ghost.md"
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Maya（Quality Reviewer）",
            "--level", "2",
            "--purpose", "不存在的证据必须当场拒绝",
            "--evidence", str(missing),
            "--evidence-sha", "0" * 64)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)
        self.assertFalse((self.task_dir / "NEXT-HANDOFF.json").exists())

    def test_unknown_hash_rejected_at_filing(self) -> None:
        """证据文件存在但声明的 SHA-256 对不上（未知哈希）⇒ 提交时即拒。"""
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Maya（Quality Reviewer）",
            "--level", "2",
            "--purpose", "未知哈希当场拒绝",
            "--evidence", str(self.quality_report),
            "--evidence-sha", "f" * 64)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)
        self.assertFalse((self.task_dir / "NEXT-HANDOFF.json").exists())

    def test_cross_department_escalates_to_pm(self) -> None:
        """无白名单模式时跨部门交接 ⇒ 升级 PM（不自动批准）。"""
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Wendy（Executor（文档）部门）",
            "--level", "2",
            "--purpose", "跨部门交接升级 PM",
            "--evidence", str(self.quality_report),
            "--evidence-sha", _sha(self.quality_report))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertFalse(data["auto_approved"])
        self.assertIn("cross-department", data["escalations"])

    def test_live_deploy_release_targets_always_escalate(self) -> None:
        for target in ("live", "deploy", "release"):
            with self.subTest(target=target):
                proc = self._propose("--pattern", "rerun", "--target", target)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                data = self._read_proposal()
                self.assertFalse(data["auto_approved"])
                self.assertTrue(data["escalations"], target)
                (self.task_dir / "NEXT-HANDOFF.json").unlink()

    def test_target_keyword_in_purpose_escalates(self) -> None:
        proc = self._propose("--purpose", "直接部署 live 环境")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertFalse(data["auto_approved"])
        self.assertTrue(data["escalations"])

    def test_level_bounds_enforced(self) -> None:
        for bad in ("0", "5"):
            proc = self._propose("--level", bad)
            self.assertNotEqual(proc.returncode, 0, bad)
            self.assertIn("STOPPED", proc.stderr)
            self.assertFalse((self.task_dir / "NEXT-HANDOFF.json").exists(),
                             "level=%s must not file a proposal" % bad)

    def test_decline_records_who_and_why(self) -> None:
        self._propose()
        proc = self._run("propose-decline", "--task-dir", str(self.task_dir),
                         "--by", "Jack", "--reason", "排线冲突，改派 Quinn")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertEqual(data["status"], "declined")
        self.assertEqual(len(data["declines"]), 1)
        self.assertEqual(data["declines"][0]["by"], "Jack")
        self.assertEqual(data["declines"][0]["reason"], "排线冲突，改派 Quinn")
        self.assertEqual(
            data["declines"][0]["evidence_shas"], [_sha(self.quality_report)])

    def test_decline_without_proposal_rejected(self) -> None:
        proc = self._run("propose-decline", "--task-dir", str(self.task_dir),
                         "--by", "Jack", "--reason", "无提案可拒")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)

    def test_declined_station_cannot_be_silently_refiled(self) -> None:
        """同一 next station 被拒后，同证据静默重提 ⇒ 拒。"""
        self._propose()
        self._run("propose-decline", "--task-dir", str(self.task_dir),
                  "--by", "Jack", "--reason", "证据不足")
        proc = self._propose()
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)

    def test_revised_proposal_with_new_evidence_allowed(self) -> None:
        """修订提案引用新证据 ⇒ 允许重提，且拒绝记录保留（谁/为何）。"""
        self._propose()
        self._run("propose-decline", "--task-dir", str(self.task_dir),
                  "--by", "Jack", "--reason", "证据不足")
        new_evidence = _write(
            self.task_dir / "reports" / "quality-r2.md",
            QUALITY_REPORT.replace("example.py", "example_v2.py"))
        proc = self._run(
            "propose",
            "--task-dir", str(self.task_dir),
            "--suggest-task", "KOS-PROP-NEXT-001",
            "--next-role", "Maya（Quality Reviewer）",
            "--level", "2",
            "--purpose", "修订提案：补充新证据后重提",
            "--evidence", str(self.quality_report),
            "--evidence-sha", _sha(self.quality_report),
            "--evidence", str(new_evidence),
            "--evidence-sha", _sha(new_evidence))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self._read_proposal()
        self.assertNotEqual(data["status"], "declined")
        self.assertEqual(len(data["declines"]), 1)
        self.assertEqual(data["declines"][0]["by"], "Jack")
        self.assertEqual(len(data["evidence"]), 2)

    def test_declined_proposals_not_surfaced_in_inbox(self) -> None:
        self._propose()
        self._run("propose-decline", "--task-dir", str(self.task_dir),
                  "--by", "Jack", "--reason", "排线冲突")
        watch = self._run("watch", "--kos-root", str(self.kos_root), "--all")
        self.assertEqual(watch.returncode, 0, watch.stderr)
        self.assertIn("交接提案", watch.stdout)
        self.assertNotIn("KOS-PROP-SRC-001", watch.stdout.split("交接提案")[1])


class TestDispatchUnchanged(ProposeCase):
    """决策 4：dispatch 不加任何 worker 面能力（表面钉死，现状不弱化）。"""

    def test_dispatch_flag_surface_pinned(self) -> None:
        proc = self._run("dispatch", "--help")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        flags = sorted(set(re.findall(r"--[a-z-]+", proc.stdout)) - {"--help"})
        # KOS-DISPATCH-GUARD-TOOLIZE-001: dispatch gains the seat-guard flags
        # (--requested N / --force) on top of the pinned O95 surface; still no
        # worker-facing capability (the guard only refuses full departments).
        self.assertEqual(flags, [
            "--department", "--force", "--members", "--packet", "--requested",
            "--role", "--task-name",
        ])

    def test_dispatch_still_renders_standard_block(self) -> None:
        packet = _write(self.task_dir / "packets" / "p.md", "x")
        proc = self._run("dispatch", "--packet", str(packet),
                         "--role", "Executor（代码）")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        lines = proc.stdout.strip().splitlines()
        self.assertEqual(len(lines), 5)
        self.assertTrue(lines[0].startswith("任务："))
        self.assertTrue(lines[4], "授权，直接执行")


if __name__ == "__main__":
    unittest.main()
