"""KOS-ACK-WORKTREE-GUARD-001: ack refuses to freeze a report while a worker
badge in BOARD.md is still ``working`` on the same task.

Contracts (red-first):
  (a) ack is refused (non-zero exit, clear error) when a worker's badge is
      ``working`` on the report's task ID.
  (b) ack succeeds once the badge is ``idle`` or on a different task.
  (c) ``--force-while-working`` overrides the guard and acks successfully.
  (d) a missing BOARD.md does not break existing ack behaviour (treated as
      no active badge).

All cases run inside a temporary KOS_PM_POLL_WORK_DIR sandbox; the real
workspace and board are never touched.
"""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
TOOL = Path(os.environ.get("KOS_TEST_PM_POLL_TOOL", str(KOS / "kos-pm-poll.py")))
BOARD_TOOL_SRC = KOS / "kos-board.py"

# A clean terminal-state report that passes lint.
CLEAN_BODY = (
    "DONE\nLucy (Executor); runtime identity: Codex\n\n## 結論\n\n正文。\n\n"
    "已交牌\n"
    "NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; "
    "input=KOS-ACK-WORKTREE-GUARD-001/instructions/code-r1.md+" + "0" * 64 + "\n"
)

BOARD_HEADER = (
    "# 岗位牌子（PM 登记挂「待转达」，worker claim 后翻「工作中」，"
    "收尾运行 kos-role-release.sh 改回「空闲」）\n"
    "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n|---|---|---|---|---|\n"
)
ROSTER_HEADER = "# 岗位花名册\n| 名字 | 部门 |\n|---|---|\n"


def _board_row(name: str, badge: str, task: str,
               updated: str = "2026-12-01 10:00",
               note: str = "") -> str:
    return f"| {name} | {badge} | {task} | {updated} | {note} |\n"


class AckBadgeGuardTests(unittest.TestCase):
    """Badge-guard: ack is blocked while a worker is ``working`` on the task."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-ack-badge-guard-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        # Both KOS_PM_POLL_WORK_DIR (pm-poll) and KOS_HOME (kos-board subprocess)
        # point at the sandbox so the real board is never read.
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        os.environ["KOS_HOME"] = str(self.home)
        # Sandbox tools/ holds the real kos-board.py for board parsing.
        tools = self.home / "tools"
        tools.mkdir()
        shutil.copy(BOARD_TOOL_SRC, tools / "kos-board.py")
        # Sandbox roles dir and roster (Lucy is the only worker).
        roles = self.home / "KOS-ROLES-001"
        (roles / "roles").mkdir(parents=True)
        (roles / "roles" / "ROSTER.md").write_text(
            ROSTER_HEADER + "| Lucy | Executor（代码） |\n",
            encoding="utf-8",
        )
        self.board = roles / "BOARD.md"
        self.task_id = "FAKE-TASK-001"

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        os.environ.pop("KOS_HOME", None)
        self._tmp.cleanup()

    # --- helpers ---

    def _write_board(self, content: str) -> None:
        self.board.write_text(content, encoding="utf-8")

    def _write_report(self, task: str = "", body: str = CLEAN_BODY) -> Path:
        t = task or self.task_id
        d = self.home / t / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / "code-r1.md"
        p.write_text(body, encoding="utf-8")
        return p

    def _run(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(TOOL), *args],
            capture_output=True, text=True, timeout=120,
            env=dict(os.environ),
        )

    def _ack_exists(self) -> bool:
        return (self.home / "REPORT_ACK.json").is_file()

    # --- (a) ack refused while worker is working on the same task ---

    def test_ack_refused_when_worker_working_on_task(self) -> None:
        """Guard blocks ack: Lucy is ``working`` on FAKE-TASK-001."""
        self._write_board(
            BOARD_HEADER
            + _board_row("Lucy", "工作中", self.task_id,
                         note="claim=2026-12-01 10:00")
        )
        report = self._write_report()
        proc = self._run("ack", str(report))
        self.assertNotEqual(proc.returncode, 0,
                            f"expected non-zero exit; stdout={proc.stdout!r} "
                            f"stderr={proc.stderr!r}")
        combined = proc.stdout + proc.stderr
        self.assertIn("Lucy", combined,
                      "error message must name the blocking worker")
        self.assertIn(self.task_id, combined,
                      "error message must name the blocking task")
        self.assertFalse(self._ack_exists(),
                         "REPORT_ACK.json must NOT be written when guard fires")

    # --- (b) ack succeeds when badge is idle ---

    def test_ack_succeeds_when_worker_idle(self) -> None:
        """No active badge: Lucy is idle, ack proceeds normally."""
        self._write_board(
            BOARD_HEADER
            + _board_row("Lucy", "空闲", "")
        )
        report = self._write_report()
        proc = self._run("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0,
                         f"expected success; stderr={proc.stderr!r}")
        self.assertIn("ACKED", proc.stdout)

    def test_ack_succeeds_when_worker_on_different_task(self) -> None:
        """Worker is busy on a *different* task: guard must not fire."""
        self._write_board(
            BOARD_HEADER
            + _board_row("Lucy", "工作中", "OTHER-TASK-999",
                         note="claim=2026-12-01 10:00")
        )
        report = self._write_report()
        proc = self._run("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0,
                         f"expected success; stderr={proc.stderr!r}")
        self.assertIn("ACKED", proc.stdout)

    # --- (c) --force-while-working overrides the guard ---

    def test_force_while_working_overrides_guard(self) -> None:
        """--force-while-working lets ack proceed despite an active badge."""
        self._write_board(
            BOARD_HEADER
            + _board_row("Lucy", "工作中", self.task_id,
                         note="claim=2026-12-01 10:00")
        )
        report = self._write_report()
        proc = self._run("ack", str(report),
                         "--no-lint-gate", "--force-while-working")
        self.assertEqual(proc.returncode, 0,
                         f"expected success with --force-while-working; "
                         f"stderr={proc.stderr!r}")
        self.assertIn("ACKED", proc.stdout)

    # --- (d) missing BOARD.md does not break ack ---

    def test_missing_board_does_not_break_ack(self) -> None:
        """When BOARD.md is absent ack treats it as no active badge and succeeds."""
        # Deliberately do NOT create BOARD.md.
        self.assertFalse(self.board.exists(), "pre-condition: board absent")
        report = self._write_report()
        proc = self._run("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0,
                         f"expected success without BOARD.md; "
                         f"stderr={proc.stderr!r}")
        self.assertIn("ACKED", proc.stdout)


if __name__ == "__main__":
    unittest.main()
