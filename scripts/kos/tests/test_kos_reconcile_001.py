"""KOS-RECONCILE-001：BOARD.md 与 CURRENT.json 的只读对账，以及 live/repo 版本差。

所有用例都在临时目录里造假数据，绝不读写真实 ``KOS_HOME``；唯一例外是
ack 集成用例，它把 ``KOS_PM_POLL_WORK_DIR`` 与该临时目录绑定后运行真实的
``kos-pm-poll.py ack``。
"""
from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / "scripts" / "kos" / "kos-reconcile.py"
POLL = ROOT / "scripts" / "kos" / "kos-pm-poll.py"

BOARD_HEADER = (
    "# 岗位牌子（测试用）\n"
    "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n"
    "|---|---|---|---|---|\n"
)

ROSTER = (
    "| 名字 | 角色 | 备注 |\n"
    "|---|---|---|\n"
    "| Cole | Executor（代码） | 代码 |\n"
    "| Ivy | Executor（记录/文档） | 文档 |\n"
    "| 部门池 | 成员 | 说明 |\n"
    "| Executor（代码）部门 | Cole | 代码池 |\n"
)


def load_reconcile():
    spec = importlib.util.spec_from_file_location("kos_reconcile_under_test", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class ReconcileTestBase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.home = Path(self._tmp.name)
        roles_dir = self.home / "KOS-ROLES-001"
        (roles_dir / "roles").mkdir(parents=True)
        (roles_dir / "roles" / "ROSTER.md").write_text(ROSTER, encoding="utf-8")
        self.write_board([])

    def tearDown(self):
        self._tmp.cleanup()

    # ---------------------------------------------------------------- fixtures

    def write_board(self, rows):
        """rows: [(名字, 牌子, 任务, 更新时间, 备注)]"""
        body = "".join("| " + " | ".join(row) + " |\n" for row in rows)
        (self.home / "KOS-ROLES-001" / "BOARD.md").write_text(
            BOARD_HEADER + body, encoding="utf-8")

    def write_current(self, task, **overrides):
        task_dir = self.home / task
        task_dir.mkdir(parents=True, exist_ok=True)
        data = {
            "schema": 2,
            "task_id": task,
            "role": "Executor（代码）",
            "state": "READY_TO_DISPATCH",
            "claimed_by": None,
            "claimed_at": None,
            "badge_claimed_by": None,
            "badge_task_id": None,
            "package_path": None,
            "updated_at": "2026-12-10T09:50:00+08:00",
        }
        data.update(overrides)
        (task_dir / "CURRENT.json").write_text(
            json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        return task_dir

    def write_packet(self, task, role="Executor（代码）"):
        text = (
            "**你的角色：%s（测试包）。**\n\n"
            "- 角色：%s\n" % (role, role)
        )
        path = self.home / task / "instructions" / "code-r1.md"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return str(path)

    # ---------------------------------------------------------------- helpers

    def run_cli(self, *args):
        return subprocess.run(
            [sys.executable, "-I", "-B", str(SCRIPT), *args],
            capture_output=True, text=True, check=False,
        )

    def collect(self):
        module = load_reconcile()
        return module, module.collect_drifts(str(self.home))


class BoardCurrentReconcileTest(ReconcileTestBase):
    def test_consistent_state_has_no_drift(self):
        # 开工中的任务：看板工作中 + CURRENT CLAIMED。
        self.write_current("TASK-1", state="CLAIMED", claimed_by="Cole",
                           claimed_at="2026-12-10T09:55:00+08:00")
        # 已收尾的任务：看板空闲（保留历史任务名）+ CURRENT COMPLETED。
        self.write_current("TASK-2", state="COMPLETED", claimed_by="Ivy",
                           updated_at="2026-12-10T08:00:00+08:00")
        self.write_board([
            ("Cole", "工作中", "TASK-1", "2026-12-10 09:56", "claim=2026-12-10 09:55"),
            ("Ivy", "空闲", "TASK-2", "2026-12-10 08:01", "done=2026-12-10 08:01"),
        ])
        module, result = self.collect()
        self.assertEqual(result.drifts, [])
        self.assertEqual(result.tasks, 2)
        self.assertEqual(result.board_rows, 2)
        out = module.format_report(str(self.home), result)
        self.assertIn("RECONCILE: OK tasks=2 board_rows=2", out)
        proc = self.run_cli("--home", str(self.home))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("RECONCILE: OK", proc.stdout)

    def test_board_working_but_current_unclaimed(self):
        self.write_current("TASK-1", state="READY_TO_DISPATCH")
        self.write_board([
            ("Cole", "工作中", "TASK-1", "2026-12-10 09:58", "claim=2026-12-10 09:58"),
        ])
        module, result = self.collect()
        kinds = [d["kind"] for d in result.drifts]
        self.assertIn("board-working-current-unclaimed", kinds)
        out = module.format_report(str(self.home), result)
        self.assertIn("看板工作中→CURRENT未claim", out)
        self.assertIn("Cole", out)
        self.assertIn("2026-12-10 09:58", out)
        self.assertIn("READY_TO_DISPATCH", out)
        self.assertIn("RECONCILE: DRIFT 1", out)

    def test_board_working_but_current_missing(self):
        # 只有 reports/ 的目录也算任务目录，但没有 CURRENT。
        reports = self.home / "TASK-9" / "reports"
        reports.mkdir(parents=True)
        self.write_board([
            ("Cole", "工作中", "TASK-9", "2026-12-10 09:58", ""),
        ])
        module, result = self.collect()
        self.assertIn("board-working-current-missing", [d["kind"] for d in result.drifts])
        out = module.format_report(str(self.home), result)
        self.assertIn("看板工作中→CURRENT缺失", out)

    def test_current_claimed_but_board_idle(self):
        self.write_current("TASK-1", state="CLAIMED", claimed_by="Cole",
                           claimed_at="2026-12-10T09:55:00+08:00")
        self.write_board([
            ("Cole", "空闲", "TASK-1", "2026-12-10 09:56", "done=2026-12-10 09:56"),
        ])
        module, result = self.collect()
        self.assertIn("current-claimed-board-idle", [d["kind"] for d in result.drifts])
        out = module.format_report(str(self.home), result)
        self.assertIn("CURRENT已claim→看板空闲", out)

    def test_current_claimed_but_no_board_row(self):
        self.write_current("TASK-1", state="CLAIMED", claimed_by="Cole",
                           claimed_at="2026-12-10T09:55:00+08:00")
        module, result = self.collect()
        self.assertIn("current-claimed-board-missing", [d["kind"] for d in result.drifts])

    def test_current_terminal_but_board_still_working(self):
        self.write_current("TASK-1", state="COMPLETED", claimed_by="Cole",
                           updated_at="2026-12-10T10:10:00+08:00")
        self.write_board([
            ("Cole", "工作中", "TASK-1", "2026-12-10 09:58", "claim=2026-12-10 09:58"),
        ])
        module, result = self.collect()
        self.assertIn("board-working-current-terminal", [d["kind"] for d in result.drifts])
        out = module.format_report(str(self.home), result)
        self.assertIn("CURRENT已终态→看板仍工作中", out)

    def test_role_mismatch_against_roster(self):
        self.write_current("TASK-1", state="CLAIMED", claimed_by="Cole",
                           claimed_at="2026-12-10T09:55:00+08:00",
                           role="Executor（记录/文档）")
        self.write_board([
            ("Cole", "工作中", "TASK-1", "2026-12-10 09:58", "claim=2026-12-10 09:58"),
        ])
        module, result = self.collect()
        self.assertIn("role-mismatch-roster", [d["kind"] for d in result.drifts])
        out = module.format_report(str(self.home), result)
        self.assertIn("角色不一致·名册", out)
        self.assertIn("Executor（记录/文档）", out)
        self.assertIn("Executor（代码）", out)

    def test_role_mismatch_against_packet(self):
        package = self.write_packet("TASK-1", role="Publish")
        self.write_current("TASK-1", role="Executor（代码）", package_path=package)
        module, result = self.collect()
        self.assertIn("role-mismatch-packet", [d["kind"] for d in result.drifts])
        out = module.format_report(str(self.home), result)
        self.assertIn("角色不一致·packet", out)

    def test_role_aliases_do_not_false_positive(self):
        # CURRENT 与 packet 都用部门池别名，名册用正名：规范化后应一致。
        package = self.write_packet("TASK-1", role="Executor（代码）部门")
        self.write_current("TASK-1", state="CLAIMED", claimed_by="Cole",
                           claimed_at="2026-12-10T09:55:00+08:00",
                           role="Executor（代码）部门", package_path=package)
        self.write_board([
            ("Cole", "工作中", "TASK-1", "2026-12-10 09:58", "claim=2026-12-10 09:58"),
        ])
        _module, result = self.collect()
        self.assertEqual(result.drifts, [])

    def test_packet_heading_with_task_description(self):
        task_dir = self.write_current("TASK-1", role="Executor（代码）部门")
        packet = task_dir / "packet.md"
        packet.write_text("**你的角色：Executor（代码）部门。你不是 PM。**\n", encoding="utf-8")
        self.write_current("TASK-1", role="Executor（代码）部门", package_path=str(packet))
        _module, result = self.collect()
        self.assertEqual(result.drifts, [])

    def test_fail_on_drift_exit_codes(self):
        self.write_current("TASK-1", state="READY_TO_DISPATCH")
        self.write_board([
            ("Cole", "工作中", "TASK-1", "2026-12-10 09:58", ""),
        ])
        # 默认只打印，退出码 0。
        plain = self.run_cli("--home", str(self.home))
        self.assertEqual(plain.returncode, 0, plain.stderr)
        self.assertIn("RECONCILE: DRIFT 1", plain.stdout)
        # --fail-on-drift 发现差异退非 0。
        strict = self.run_cli("--home", str(self.home), "--fail-on-drift")
        self.assertNotEqual(strict.returncode, 0)

    def test_fail_on_drift_is_zero_when_clean(self):
        self.write_current("TASK-1", state="COMPLETED")
        self.write_board([
            ("Cole", "空闲", "TASK-1", "2026-12-10 09:58", "done=2026-12-10 09:58"),
        ])
        proc = self.run_cli("--home", str(self.home), "--fail-on-drift")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("RECONCILE: OK", proc.stdout)

    def test_unreadable_current_is_reported_not_silent(self):
        task_dir = self.home / "TASK-1"
        task_dir.mkdir()
        (task_dir / "CURRENT.json").write_text("{not json", encoding="utf-8")
        module, result = self.collect()
        self.assertIn("current-unreadable", [d["kind"] for d in result.drifts])
        out = module.format_report(str(self.home), result)
        self.assertIn("CURRENT无法读取", out)


class LiveDriftTest(ReconcileTestBase):
    def make_trees(self):
        live = self.home / "tools"
        live.mkdir(parents=True, exist_ok=True)
        repo = self.home / "repo" / "scripts" / "kos"
        repo.mkdir(parents=True, exist_ok=True)
        (live / "kos-board.py").write_text("# live old\n", encoding="utf-8")
        (repo / "kos-board.py").write_text("# repo new\n", encoding="utf-8")
        (live / "kos-only-live.py").write_text("# live only\n", encoding="utf-8")
        (repo / "kos-only-repo.py").write_text("# repo only\n", encoding="utf-8")
        return live, repo

    def test_live_drift_reports_hash_differences(self):
        _live, repo = self.make_trees()
        proc = self.run_cli("--home", str(self.home), "--live-drift",
                            "--repo", str(repo.parents[1]))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("kos-board.py", proc.stdout)
        self.assertIn("live=#", proc.stdout)
        self.assertIn("repo=#", proc.stdout)
        self.assertIn("RECONCILE-LIVE: DRIFT", proc.stdout)

    def test_live_drift_lists_one_sided_files(self):
        _live, repo = self.make_trees()
        module = load_reconcile()
        result = module.collect_live_drift(str(self.home), str(repo.parents[1]))
        names = {d["file"] for d in result.diffs}
        self.assertEqual(names, {"kos-board.py", "kos-only-live.py", "kos-only-repo.py"})
        out = module.format_live_report(str(self.home), str(repo.parents[1]), result)
        self.assertIn("live=#", out)
        self.assertIn("repo=#", out)

    def test_live_drift_fail_on_drift(self):
        _live, repo = self.make_trees()
        proc = self.run_cli("--home", str(self.home), "--live-drift",
                            "--repo", str(repo.parents[1]), "--fail-on-drift")
        self.assertNotEqual(proc.returncode, 0)

    def test_live_drift_is_read_only(self):
        live, repo = self.make_trees()
        before = {p.name: p.read_bytes() for p in live.glob("*.py")}
        self.run_cli("--home", str(self.home), "--live-drift",
                     "--repo", str(repo.parents[1]))
        after = {p.name: p.read_bytes() for p in live.glob("*.py")}
        self.assertEqual(before, after)


class AckReconcileHookTest(ReconcileTestBase):
    def test_ack_prints_reconcile_warning_and_keeps_exit_zero(self):
        self.write_current("TASK-1", state="READY_TO_DISPATCH")
        self.write_board([
            ("Cole", "工作中", "TASK-1", "2026-12-10 09:58", ""),
        ])
        report = self.home / "TASK-1" / "reports" / "r1.md"
        report.parent.mkdir(parents=True)
        report.write_text("DONE: reconcile hook test\n", encoding="utf-8")
        env = dict(os.environ)
        env.update({
            "KOS_PM_POLL_WORK_DIR": str(self.home),
            "KOS_HOME": str(self.home),
            "HOME": str(self.home),
        })
        proc = subprocess.run(
            [sys.executable, "-B", str(POLL), "ack", str(report),
             "--no-lint-gate", "--force-while-working", "--no-suggest"],
            capture_output=True, text=True, env=env, check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertIn("RECONCILE-DRIFT", proc.stdout)
        self.assertIn("TASK-1", proc.stdout)


if __name__ == "__main__":
    unittest.main()