"""KOS-SEAT-TOOLIZE-001: department seat preflight + badge nudge channel.

All cases run against a temporary KOS_HOME with the real external
kos-board.py copied in; the live BOARD.md / QUEUE.json are never touched.
kos-seat-preflight.py must reuse kos-board.py's state logic (load/roster/
_queue_owners/ROLE_ALIASES) instead of duplicating it.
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

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
TOOL = KOS / "kos-seat-preflight.py"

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


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


# KOS-SEAT-TOOLIZE-001: cases that need the machine-local external
# kos-board.py are gated on its existence so hosted CI (without it) runs green.
EXTERNAL_BOARD_TOOL = Path(os.environ.get(
    "KOS_TEST_EXTERNAL_BOARD_TOOL",
    "/Users/doubleshy0n/.kos-work/Universe-Keyboard/tools/kos-board.py"))


def write_board(home: Path, rows: list[str]) -> None:
    text = BOARD_HEADER + "".join(row + "\n" for row in rows)
    (home / "KOS-ROLES-001" / "BOARD.md").write_text(text, encoding="utf-8")


def write_queue(home: Path, items: list[dict]) -> None:
    (home / "QUEUE.json").write_text(
        json.dumps({"items": items}, ensure_ascii=False), encoding="utf-8")


def add_report(home: Path, task: str, filename: str, head: str) -> Path:
    d = home / task / "reports"
    d.mkdir(parents=True, exist_ok=True)
    p = d / filename
    p.write_text(head + "\n\nbody\n", encoding="utf-8")
    return p


def init_home(root: Path) -> Path:
    home = root / "home"
    roles = home / "KOS-ROLES-001" / "roles"
    tools = home / "tools"
    roles.mkdir(parents=True)
    tools.mkdir(parents=True)
    (roles / "ROSTER.md").write_text(ROSTER, encoding="utf-8")
    if EXTERNAL_BOARD_TOOL.is_file():
        (tools / "kos-board.py").write_text(
            EXTERNAL_BOARD_TOOL.read_text(encoding="utf-8"), encoding="utf-8")
    return home


def run_tool(home: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [PY, "-B", str(TOOL), *args],
        env={**os.environ, "KOS_HOME": str(home), "UK_REPO": str(REPO)},
        capture_output=True, text=True, timeout=120)


@unittest.skipUnless(EXTERNAL_BOARD_TOOL.is_file(), "external kos-board.py not present")
class SeatPreflightTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self.tmp.name))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_idle_worker_with_no_inflight_is_free(self) -> None:
        write_board(self.home, ["| Ivy | 空闲 | KOS-OLD-001 | 2026-11-30 08:00 | done=2026-11-30 07:00 |"])
        r = run_tool(self.home, "--department", "quality")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("FREE=2/2", r.stdout)
        self.assertIn("Ivy", r.stdout)
        self.assertIn("FREE", r.stdout.splitlines()[0])

    def test_claimed_badge_occupies_even_when_queue_absent(self) -> None:
        write_board(self.home, [
            "| Ivy | 工作中 | KOS-DEMO-001 | 2026-11-30 08:00 | |",
            "| Pete | 工作中 | KOS-DEMO-004 | 2026-11-30 08:00 | |",
        ])
        r = run_tool(self.home, "--department", "quality")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("FREE=0/2", r.stdout)
        self.assertIn("OCCUPIED", r.stdout)
        self.assertIn("badge=工作中", r.stdout)
        self.assertIn("KOS-DEMO-001", r.stdout)

    def test_reserved_badge_occupies(self) -> None:
        write_board(self.home, [
            "| Ivy | 已预占 | KOS-DEMO-002 | 2026-11-30 08:00 | 预占（TTL 600s） |",
            "| Pete | 工作中 | KOS-DEMO-004 | 2026-11-30 08:00 | |",
        ])
        r = run_tool(self.home, "--department", "quality")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("badge=已预占", r.stdout)

    def test_queue_inflight_occupies_despite_idle_badge(self) -> None:
        # Stale board text: BOARD.md says 空闲 but QUEUE.json still holds a
        # registered task without a terminal report for this worker.
        write_board(self.home, [
            "| Ivy | 空闲 | KOS-DONE-001 | 2026-11-30 08:00 | |",
            "| Pete | 工作中 | KOS-DEMO-004 | 2026-11-30 08:00 | |",
        ])
        write_queue(self.home, [{"zone": "queue", "owner": "Ivy", "id": "KOS-INFLIGHT-001"}])
        r = run_tool(self.home, "--department", "quality")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("FREE=0/2", r.stdout)
        self.assertIn("occupied-by-task-id=KOS-INFLIGHT-001", r.stdout)

    def test_queue_item_with_terminal_report_does_not_occupy(self) -> None:
        # O121 semantics (reused via kos-board _queue_owners): a QUEUE item
        # whose task already has a DONE report is history, not in-flight.
        write_board(self.home, ["| Ivy | 空闲 | KOS-DONE-001 | 2026-11-30 08:00 | |"])
        write_queue(self.home, [{"zone": "queue", "owner": "Ivy", "id": "KOS-DONE-001"}])
        add_report(self.home, "KOS-DONE-001", "code-r1.md", "DONE")
        r = run_tool(self.home, "--department", "quality")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("FREE=2/2", r.stdout)

    def test_department_alias_resolves_pool(self) -> None:
        write_board(self.home, ["| Cole | 工作中 | KOS-CODE-001 | 2026-11-30 08:00 | |"])
        r = run_tool(self.home, "--department", "code")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("FREE=0/1", r.stdout)
        self.assertIn("Cole", r.stdout)
        self.assertNotIn("Ivy", r.stdout.splitlines()[0])
        # Quality seats are untouched by the code-pool run.
        r2 = run_tool(self.home, "--department", "Executor（代码）")
        self.assertEqual(r2.returncode, 2, r2.stdout + r2.stderr)
        self.assertIn("FREE=0/1", r2.stdout)

    def test_missing_board_row_treated_idle(self) -> None:
        # No BOARD.md rows at all (fresh home): every roster member is idle.
        r = run_tool(self.home, "--department", "quality")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("FREE=2/2", r.stdout)
        # Read-only: a missing BOARD.md must not be created by the check.
        self.assertFalse((self.home / "KOS-ROLES-001" / "BOARD.md").exists())

    def test_require_free_threshold(self) -> None:
        write_board(self.home, ["| Ivy | 工作中 | KOS-DEMO-001 | 2026-11-30 08:00 | |"])
        ok = run_tool(self.home, "--department", "quality", "--require-free", "1")
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        tight = run_tool(self.home, "--department", "quality", "--require-free", "2")
        self.assertEqual(tight.returncode, 2, tight.stdout + tight.stderr)

    def test_json_output(self) -> None:
        write_board(self.home, ["| Ivy | 工作中 | KOS-DEMO-001 | 2026-11-30 08:00 | |"])
        r = run_tool(self.home, "--department", "quality", "--json")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        data = json.loads(r.stdout)
        self.assertEqual(data["department"], "Quality")
        self.assertEqual(data["free"], 1)
        self.assertEqual(data["total"], 2)
        by_name = {w["name"]: w for w in data["workers"]}
        self.assertFalse(by_name["Ivy"]["free"])
        self.assertEqual(by_name["Ivy"]["badge"], "工作中")
        self.assertEqual(by_name["Ivy"]["task"], "KOS-DEMO-001")
        self.assertTrue(by_name["Pete"]["free"])

    def test_unknown_department_errors_without_touching_board(self) -> None:
        before = None
        board = self.home / "KOS-ROLES-001" / "BOARD.md"
        write_board(self.home, ["| Ivy | 空闲 | | | |"])
        before = board.read_text(encoding="utf-8")
        r = run_tool(self.home, "--department", "nosuchpool")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertEqual(board.read_text(encoding="utf-8"), before)


@unittest.skipUnless(EXTERNAL_BOARD_TOOL.is_file(), "external kos-board.py not present")
class BadgeNudgeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self.tmp.name))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def board_text(self) -> str:
        return (self.home / "KOS-ROLES-001" / "BOARD.md").read_text(encoding="utf-8")

    def test_nudge_when_terminal_report_and_unreleased_badge(self) -> None:
        write_board(self.home, ["| Ivy | 工作中 | KOS-STALE-001 | 2026-11-30 08:00 | |"])
        add_report(self.home, "KOS-STALE-001", "code-r1.md", "DONE")
        r = run_tool(self.home, "--nudge", "--department", "quality")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(len(r.stdout.strip().splitlines()), 1, r.stdout)
        line = r.stdout.strip()
        self.assertIn("Quality", line)          # addressed by board role
        self.assertIn("KOS-STALE-001", line)    # task id
        self.assertIn("KOS-STALE-001/reports/code-r1.md", line)  # report path
        self.assertNotIn("Ivy", line)           # no personal names

    def test_no_nudge_when_no_terminal_report(self) -> None:
        write_board(self.home, ["| Ivy | 工作中 | KOS-LIVE-001 | 2026-11-30 08:00 | |"])
        r = run_tool(self.home, "--nudge", "--department", "quality")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.strip(), "")

    def test_no_nudge_when_badge_released(self) -> None:
        write_board(self.home, ["| Ivy | 空闲 | KOS-STALE-001 | 2026-11-30 08:00 | |"])
        add_report(self.home, "KOS-STALE-001", "code-r1.md", "DONE")
        r = run_tool(self.home, "--nudge", "--department", "quality")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.strip(), "")

    def test_nudge_covers_non_done_terminal_heads(self) -> None:
        write_board(self.home, ["| Ivy | 工作中 | KOS-STALE-002 | 2026-11-30 08:00 | |"])
        add_report(self.home, "KOS-STALE-002", "code-r1.md", "FAIL")
        r = run_tool(self.home, "--nudge", "--department", "quality")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("FAIL", r.stdout)
        self.assertIn("KOS-STALE-002", r.stdout)

    def test_nudge_ignores_non_terminal_report(self) -> None:
        write_board(self.home, ["| Ivy | 工作中 | KOS-LIVE-002 | 2026-11-30 08:00 | |"])
        add_report(self.home, "KOS-LIVE-002", "wip.md", "IN-PROGRESS")
        r = run_tool(self.home, "--nudge", "--department", "quality")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.strip(), "")

    def test_nudge_is_read_only_and_never_releases_badge(self) -> None:
        write_board(self.home, [
            "| Ivy | 工作中 | KOS-STALE-001 | 2026-11-30 08:00 | |",
            "| Pete | 已预占 | KOS-STALE-003 | 2026-11-30 08:00 | 预占 |",
        ])
        add_report(self.home, "KOS-STALE-001", "code-r1.md", "DONE")
        add_report(self.home, "KOS-STALE-003", "preflight-r1.md", "PASS")
        before = self.board_text()
        r = run_tool(self.home, "--nudge", "--department", "quality")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(self.board_text(), before)  # badge state untouched
        self.assertIn("KOS-STALE-001", r.stdout)
        self.assertIn("KOS-STALE-003", r.stdout)

    def test_nudge_json_mode(self) -> None:
        write_board(self.home, ["| Ivy | 工作中 | KOS-STALE-001 | 2026-11-30 08:00 | |"])
        add_report(self.home, "KOS-STALE-001", "code-r1.md", "DONE")
        r = run_tool(self.home, "--nudge", "--json", "--department", "quality")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        data = json.loads(r.stdout)
        self.assertEqual(len(data["nudges"]), 1)
        n = data["nudges"][0]
        self.assertEqual(n["role"], "Quality")
        self.assertEqual(n["task"], "KOS-STALE-001")
        self.assertEqual(n["head"], "DONE")


if __name__ == "__main__":
    unittest.main()
