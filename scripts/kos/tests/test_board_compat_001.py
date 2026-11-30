"""KOS-BOARD-COMPAT-FIX-001: board classification precedence — 工作中 wins.

Ledger context: the live board renderer misclassified legacy-format rows.
A row like ``| Cole | 工作中 | TASK | <time> | done=<old ts> |`` (claimed by
the pre-pending-feature workflow: no ``claim=`` timestamp, stale ``done=``
remark) renders as 待转达 in ``lines``/``show`` even though the raw board
says 工作中 — the seat was genuinely working.

Required precedence (KOS-BOARD-COMPAT-FIX-001): the raw badge 工作中 takes
precedence over the pending heuristic regardless of ``claim=`` presence.
Genuine 待转达 rows (PM registration) still render 待转达; rows with a
``claim=`` timestamp are unaffected.

All cases run against a temporary KOS_HOME seeded with the repo-canonical
kos-board.py; the real BOARD.md is never touched.
"""
from __future__ import annotations

import importlib.util
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
BOARD_TOOL = KOS / "kos-board.py"
PY = sys.executable

PENDING_BADGE = "待转达"

ROSTER = """# 名册（试行）
| 名字 | 角色 | 当前担任者 | 角色卡 |
|---|---|---|---|
| Pete | Quality | Claude | Pete.md |
| Ivy | Quality | Claude | Ivy.md |
| Cole | Executor（代码） | Codex | Cole.md |
| Jack | PM | Human | Jack.md |
"""

BOARD_HEADER = """# 岗位牌子（领取角色时自动挂“工作中”，收尾运行 kos-role-release.sh 改回“空闲”）
| 名字 | 牌子 | 任务 | 更新时间 | 备注 |
|---|---|---|---|---|
"""


def init_home(root: Path) -> Path:
    """Fake KOS_HOME seeded with the repo-canonical kos-board.py."""
    home = root / "home"
    roles = home / "KOS-ROLES-001" / "roles"
    tools = home / "tools"
    roles.mkdir(parents=True)
    tools.mkdir(parents=True)
    (roles / "ROSTER.md").write_text(ROSTER, encoding="utf-8")
    (tools / "kos-board.py").write_text(
        BOARD_TOOL.read_text(encoding="utf-8"), encoding="utf-8")
    return home


def board(home: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [PY, "-B", str(home / "tools" / "kos-board.py"), *args],
        env={**os.environ, "KOS_HOME": str(home)},
        capture_output=True, text=True, timeout=120)


def write_board(home: Path, rows: list) -> None:
    text = BOARD_HEADER + "".join(row + "\n" for row in rows)
    (home / "KOS-ROLES-001" / "BOARD.md").write_text(text, encoding="utf-8")


def add_report(home: Path, task: str, filename: str, head: str) -> Path:
    d = home / task / "reports"
    d.mkdir(parents=True, exist_ok=True)
    p = d / filename
    p.write_text(head + "\n\nbody\n", encoding="utf-8")
    # Backdate past kos-board.py's 10s freshness cutoff so the stale-badge
    # warning path is deterministic regardless of test speed.
    past = time.time() - 60
    os.utime(p, (past, past))
    return p


def _line_for(stdout: str, name: str) -> str:
    lines = [l for l in stdout.splitlines() if l.startswith(name)]
    assert lines, f"no line for {name} in:\n{stdout}"
    return lines[0]


# 相对当前本地时间生成，避开硬编码时刻在 UTC CI 上落到未来的坑（_parse_ts 走
# time.mktime 本地时区解析）。
def _past_stamp(seconds_ago: int) -> str:
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(time.time() - seconds_ago))


class BoardCompatPrecedenceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self.tmp.name))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_classification_precedence_unit(self) -> None:
        """工作中 raw badge wins over the pending heuristic, claim= or not."""
        spec = importlib.util.spec_from_file_location("kb_compat", BOARD_TOOL)
        kb = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(kb)
        legacy = ["Cole", "工作中", "KOS-LEGACY-001", "2026-11-30 07:00",
                  "done=2026-11-30 06:30"]
        pending = ["Cole", PENDING_BADGE, "KOS-DEMO-001", "2026-11-30 08:00", ""]
        claimed = ["Ivy", "工作中", "KOS-RUN-001", "2026-11-30 06:00",
                   "claim=2026-11-30 06:00"]
        self.assertFalse(kb._is_pending(legacy))
        self.assertTrue(kb._is_running(legacy))
        self.assertEqual(kb._badge_display(legacy), "工作中")
        self.assertTrue(kb._is_pending(pending))
        self.assertFalse(kb._is_running(pending))
        self.assertEqual(kb._badge_display(pending), PENDING_BADGE)
        self.assertFalse(kb._is_pending(claimed))
        self.assertTrue(kb._is_running(claimed))
        self.assertEqual(kb._badge_display(claimed), "工作中")

    def test_show_renders_legacy_working_row_as_working(self) -> None:
        """The exact incident shape: 工作中 + stale done= + no claim=."""
        ts = _past_stamp(7200)
        write_board(self.home, [
            "| Cole | 工作中 | KOS-LEGACY-001 | %s | done=%s |" % (ts, ts),
            "| Jack | %s | KOS-DEMO-001 | 2026-11-30 08:00 | |" % PENDING_BADGE,
        ])
        add_report(self.home, "KOS-DEMO-001", "code-r1.md", "DONE")
        r = board(self.home, "show")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        cole_line = _line_for(r.stdout, "Cole")
        self.assertIn("工作中", cole_line)
        self.assertNotIn(PENDING_BADGE, cole_line)
        # Genuine pending rows still render 待转达.
        jack_line = _line_for(r.stdout, "Jack")
        self.assertIn(PENDING_BADGE, jack_line)

    def test_lines_counts_legacy_working_row_as_running(self) -> None:
        """Legacy working row IS a parallel line; pending is not."""
        ts = _past_stamp(7200)
        write_board(self.home, [
            "| Cole | 工作中 | KOS-LEGACY-001 | %s | done=%s |" % (ts, ts),
            "| Jack | %s | KOS-DEMO-001 | 2026-11-30 08:00 | |" % PENDING_BADGE,
        ])
        r = board(self.home, "lines", "--no-reports")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("### 当前 1 线并行状态", r.stdout)
        self.assertIn("Cole", r.stdout)
        self.assertIn("KOS-LEGACY-001", r.stdout)
        self.assertNotIn("KOS-DEMO-001", r.stdout)  # pending seat is no line

    def test_claimed_row_with_claim_stamp_unaffected(self) -> None:
        ts = _past_stamp(7200)
        write_board(self.home, [
            "| Ivy | 工作中 | KOS-RUN-001 | %s | claim=%s |" % (ts, ts),
        ])
        r = board(self.home, "show")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("工作中", _line_for(r.stdout, "Ivy"))
        r2 = board(self.home, "lines", "--no-reports")
        self.assertEqual(r2.returncode, 0, r2.stdout + r2.stderr)
        self.assertIn("### 当前 1 线并行状态", r2.stdout)

    def test_legacy_working_seat_with_terminal_report_gets_stale_warning(self) -> None:
        """Now genuinely running, a legacy seat holding a DONE report is
        flagged as 忘交卸 like any other working seat."""
        ts = _past_stamp(7200)
        write_board(self.home, [
            "| Cole | 工作中 | KOS-LEGACY-001 | %s | done=%s |" % (ts, ts),
        ])
        add_report(self.home, "KOS-LEGACY-001", "code-r1.md", "DONE")
        r = board(self.home, "show")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("⚠", r.stdout)


if __name__ == "__main__":
    unittest.main()
