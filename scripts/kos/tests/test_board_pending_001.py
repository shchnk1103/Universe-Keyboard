"""KOS-BOARD-PENDING-TOOLIZE-001: pending（待转达）board state.

Problem (ledger topic board-shows-working-before-human-paste): the PM's
dispatch registration marks a seat 工作中 the moment it runs, but the worker
only actually starts after the Human pastes the dispatch block — until then
the board over-reports active parallel lines.

Contract under test:
- PM registration (`kos-board.py set ... busy ...`) writes the badge 待转达,
  NOT 工作中; only an actual `kos-board.py claim` flips a seat to 工作中 and
  stamps a `claim=` timestamp fragment into the note column.
- `show` renders a seat by its raw-badge precedence (KOS-BOARD-COMPAT-FIX-001):
  a raw 工作中 row renders 工作中 even without a claim= timestamp (legacy
  pre-pending rows were genuinely working, never rewritten to 待转达); only
  a literal 待转达 badge (PM registration) renders 待转达. A claimed seat
  keeps rendering 工作中 and carries no stale-badge warning for pending
  seats.
- `lines` counts only truly-running (claimed) seats as parallel lines, and
  the `--target N` free-slot math uses the same occupancy definition:
  pending seats occupy a slot but are neither a running line nor free.
- `pick`/pool `claim` treat a 待转达 seat as occupied (reserved for its
  registered task); `claim --name` on the pending member's own task flips it
  to 工作中, a different task stays rejected.
- `kos-seat-preflight.py` must NOT count a 待转达 seat as FREE (FREE = badge
  released AND no in-flight task; a pending seat is on the occupied side).

All cases run against a temporary KOS_HOME seeded with the repo-canonical
scripts/kos/kos-board.py; the live BOARD.md / QUEUE.json are never touched.
"""
from __future__ import annotations

import json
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
PREFLIGHT_TOOL = KOS / "kos-seat-preflight.py"
PY = sys.executable

PENDING_BADGE = "待转达"
CLAIM_RE = re.compile(r"claim=(\d{4}-\d{2}-\d{2} \d{2}:\d{2})")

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


def preflight(home: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [PY, "-B", str(PREFLIGHT_TOOL), *args],
        env={**os.environ, "KOS_HOME": str(home)},
        capture_output=True, text=True, timeout=120)


def write_board(home: Path, rows: list) -> None:
    text = BOARD_HEADER + "".join(row + "\n" for row in rows)
    (home / "KOS-ROLES-001" / "BOARD.md").write_text(text, encoding="utf-8")


def rows(home: Path) -> dict:
    out = {}
    p = home / "KOS-ROLES-001" / "BOARD.md"
    if not p.exists():
        return out
    for l in p.read_text(encoding="utf-8").splitlines():
        c = [x.strip() for x in l.strip().strip("|").split("|")]
        if len(c) >= 5 and c[0] not in ("名字", "---", "") and not c[0].startswith("-"):
            out[c[0]] = c
    return out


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


class BoardPendingTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self.tmp.name))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    # --- PM registration writes the pending badge ---------------------------

    def test_registration_set_busy_writes_pending_badge(self) -> None:
        roles_dir = str(self.home / "KOS-ROLES-001")
        r = board(self.home, "set", roles_dir, "Cole", "busy", "KOS-DEMO-001")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        row = rows(self.home)["Cole"]
        self.assertEqual(row[1], PENDING_BADGE,
                         "PM 登记后牌子必须是待转达，不能直接工作中")
        self.assertEqual(row[2], "KOS-DEMO-001")
        self.assertFalse(CLAIM_RE.search(row[4] or ""),
                         "登记席没有 claim 时间戳")

    # --- show rendering ------------------------------------------------------

    def test_show_renders_pending_and_legacy_rows(self) -> None:
        # Cole: PM-registered pending badge. Pete: legacy pre-fix row written
        # by the old claim (工作中, no claim timestamp) -> renders 工作中
        # (KOS-BOARD-COMPAT-FIX-001: raw 工作中 takes precedence).
        # Ivy: genuinely claimed seat -> keeps rendering 工作中.
        # 工作中行的更新时间用相对当前时刻生成：忘交卸 ⚠ 需要报告 mtime 晚于
        # 席位时间，硬编码时刻在 UTC CI 上会落到未来导致 ⚠ 恒不触发
        # （与下方 stale 测试同一坑，见其注释）。
        past_ts = time.strftime("%Y-%m-%d %H:%M", time.localtime(time.time() - 7200))
        write_board(self.home, [
            "| Cole | %s | KOS-DEMO-001 | 2026-11-30 08:00 | |" % PENDING_BADGE,
            "| Pete | 工作中 | KOS-LEGACY-001 | %s | |" % past_ts,
            "| Ivy | 工作中 | KOS-RUN-001 | %s | claim=%s |" % (past_ts, past_ts),
        ])
        add_report(self.home, "KOS-LEGACY-001", "code-r1.md", "DONE")
        r = board(self.home, "show")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("Cole", r.stdout)
        self.assertIn("Pete", r.stdout)
        self.assertIn("Ivy", r.stdout)  # 既有条目继续渲染
        self.assertIn(PENDING_BADGE, r.stdout)
        # The genuinely claimed seat still shows 工作中.
        ivy_line = [l for l in r.stdout.splitlines() if l.startswith("Ivy")][0]
        self.assertIn("工作中", ivy_line)
        # The legacy row (no claim timestamp) renders 工作中
        # (KOS-BOARD-COMPAT-FIX-001 precedence) and, holding a terminal
        # report, is now correctly flagged 忘交卸 like any working seat.
        pete_line = [l for l in r.stdout.splitlines() if l.startswith("Pete")][0]
        self.assertIn("工作中", pete_line)
        self.assertNotIn(PENDING_BADGE, pete_line)
        self.assertIn("⚠", r.stdout)

    def test_show_warns_only_for_claimed_seat_with_terminal_report(self) -> None:
        # 更新时间相对当前本地时间生成：_parse_ts 走 time.mktime 本地时区解析，
        # 硬编码时刻在 UTC CI 上会落到未来，报告过滤条件 (mtime > ts) 恒假。
        updated = time.strftime("%Y-%m-%d %H:%M", time.localtime(time.time() - 7200))
        write_board(self.home, [
            "| Ivy | 工作中 | KOS-STALE-001 | %s | claim=%s |" % (updated, updated),
        ])
        add_report(self.home, "KOS-STALE-001", "code-r1.md", "DONE")
        r = board(self.home, "show")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("⚠", r.stdout)  # claimed + terminal report -> keep warning

    # --- lines counting / --target math --------------------------------------

    def test_lines_counts_only_claimed_running(self) -> None:
        write_board(self.home, [
            "| Cole | %s | KOS-DEMO-001 | 2026-11-30 08:00 | |" % PENDING_BADGE,
            "| Pete | 工作中 | KOS-LEGACY-001 | 2026-11-30 07:00 | |",
            "| Ivy | 工作中 | KOS-RUN-001 | 2026-11-30 06:00 | claim=2026-11-30 06:00 |",
        ])
        r = board(self.home, "lines", "--no-reports")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("### 当前 2 线并行状态", r.stdout)
        self.assertIn("Ivy", r.stdout)
        self.assertNotIn("KOS-DEMO-001", r.stdout)   # pending seat is no line
        # KOS-BOARD-COMPAT-FIX-001: the legacy 工作中 row IS a running line.
        self.assertIn("KOS-LEGACY-001", r.stdout)

    def test_lines_target_math_uses_same_occupancy_definition(self) -> None:
        # 1 running + 1 pending + 1 idle, target 3: only 1 slot is really free
        # (the pending seat occupies its slot but is not a running line).
        write_board(self.home, [
            "| Cole | %s | KOS-DEMO-001 | 2026-11-30 08:00 | |" % PENDING_BADGE,
            "| Pete | 工作中 | KOS-RUN-001 | 2026-11-30 06:00 | claim=2026-11-30 06:00 |",
            "| Ivy | 空闲 | KOS-OLD-001 | 2026-11-30 05:00 | done=2026-11-30 05:00 |",
        ])
        r = board(self.home, "lines", "--target", "3", "--no-reports")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("### 当前 1 线并行状态", r.stdout)
        self.assertIn("空闲槽位 1 个", r.stdout)
        self.assertIn("Ivy", r.stdout)   # the only free member is listed
        # Pending seat is neither a free slot nor unaccounted.
        self.assertIn("待转达", r.stdout)

    # --- claim transitions ----------------------------------------------------

    def test_claim_flips_pending_seat_to_running(self) -> None:
        roles_dir = str(self.home / "KOS-ROLES-001")
        r0 = board(self.home, "set", roles_dir, "Cole", "busy", "KOS-DEMO-001")
        self.assertEqual(r0.returncode, 0, r0.stdout + r0.stderr)
        r = board(self.home, "claim", "--role", "code", "--name", "Cole",
                  "--task", "KOS-DEMO-001")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("CLAIMED: Cole", r.stdout)
        row = rows(self.home)["Cole"]
        self.assertEqual(row[1], "工作中")
        self.assertEqual(row[2], "KOS-DEMO-001")
        self.assertTrue(CLAIM_RE.search(row[4] or ""), "claim 必须写入 claim= 时间戳")

    def test_claim_name_on_pending_other_task_rejected(self) -> None:
        roles_dir = str(self.home / "KOS-ROLES-001")
        board(self.home, "set", roles_dir, "Cole", "busy", "KOS-DEMO-001")
        before = rows(self.home)["Cole"]
        r = board(self.home, "claim", "--role", "code", "--name", "Cole",
                  "--task", "KOS-OTHER-001")
        self.assertNotEqual(r.returncode, 0,
                            "待转达席位保留给其登记任务，别的任务不得抢领")
        after = rows(self.home)["Cole"]
        self.assertEqual(before[1:], after[1:])

    def test_claim_pool_skips_pending_seat(self) -> None:
        roles_dir = str(self.home / "KOS-ROLES-001")
        board(self.home, "set", roles_dir, "Cole", "busy", "KOS-DEMO-001")
        r = board(self.home, "claim", "--role", "code", "--task", "KOS-OTHER-001")
        self.assertNotEqual(r.returncode, 0, "池领不得把待转达席位当空闲领走")
        row = rows(self.home)["Cole"]
        self.assertEqual(row[1], PENDING_BADGE)

    def test_claim_resume_flips_legacy_unclaimed_row(self) -> None:
        # Pre-fix board: seat says 工作中 but carries no claim timestamp.
        write_board(self.home, [
            "| Cole | 工作中 | KOS-LEGACY-001 | 2026-11-30 07:00 | |",
        ])
        r = board(self.home, "claim", "--role", "code", "--resume", "Cole",
                  "--task", "KOS-LEGACY-001")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("CLAIMED: Cole", r.stdout)
        row = rows(self.home)["Cole"]
        self.assertEqual(row[1], "工作中")
        self.assertTrue(CLAIM_RE.search(row[4] or ""))

    def test_set_busy_overwrite_guard_still_rejects_other_task(self) -> None:
        roles_dir = str(self.home / "KOS-ROLES-001")
        board(self.home, "set", roles_dir, "Cole", "busy", "KOS-DEMO-001")
        r = board(self.home, "set", roles_dir, "Cole", "busy", "KOS-OTHER-001")
        self.assertNotEqual(r.returncode, 0, "既有占用防抢牌守卫保持不变")
        self.assertEqual(rows(self.home)["Cole"][2], "KOS-DEMO-001")


class PreflightPendingTests(unittest.TestCase):
    """kos-seat-preflight.py seat-free interaction with the pending state.

    Rule (documented decision): FREE = badge released AND no in-flight task.
    A 待转达 seat is on the OCCUPIED side — it is reserved for its registered
    task and must never be reported free.
    """

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self.tmp.name))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_pending_seat_is_occupied_not_free(self) -> None:
        write_board(self.home, [
            "| Cole | %s | KOS-DEMO-001 | 2026-11-30 08:00 | |" % PENDING_BADGE,
        ])
        r = preflight(self.home, "--department", "code")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("FREE=0/1", r.stdout)
        self.assertIn("OCCUPIED", r.stdout)
        self.assertIn("已登记待转达", r.stdout)
        j = preflight(self.home, "--department", "code", "--json")
        self.assertEqual(j.returncode, 2, j.stdout + j.stderr)
        data = json.loads(j.stdout)
        self.assertFalse(data["workers"][0]["free"])
        self.assertTrue(data["workers"][0]["pending"])
        self.assertEqual(data["free"], 0)

    def test_legacy_unclaimed_row_counts_as_occupied_not_free(self) -> None:
        # KOS-BOARD-COMPAT-FIX-001: a pre-fix 工作中 row with no claim
        # timestamp is genuinely running — occupied, never free, and no
        # longer marked pending (raw-badge precedence over the heuristic).
        write_board(self.home, [
            "| Cole | 工作中 | KOS-LEGACY-001 | 2026-11-30 07:00 | |",
        ])
        r = preflight(self.home, "--department", "code")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("FREE=0/1", r.stdout)
        self.assertIn("OCCUPIED", r.stdout)
        j = preflight(self.home, "--department", "code", "--json")
        data = json.loads(j.stdout)
        self.assertFalse(data["workers"][0]["free"])
        self.assertFalse(data["workers"][0]["pending"])

    def test_claimed_seat_stays_occupied_and_reported_running(self) -> None:
        write_board(self.home, [
            "| Cole | 工作中 | KOS-RUN-001 | 2026-11-30 06:00 | claim=2026-11-30 06:00 |",
            "| Ivy | 空闲 | | | |",
        ])
        r = preflight(self.home, "--department", "code")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("FREE=0/1", r.stdout)
        self.assertIn("OCCUPIED", r.stdout)
        j = preflight(self.home, "--department", "code", "--json")
        data = json.loads(j.stdout)
        self.assertFalse(data["workers"][0]["free"])
        self.assertFalse(data["workers"][0]["pending"])


if __name__ == "__main__":
    unittest.main()
