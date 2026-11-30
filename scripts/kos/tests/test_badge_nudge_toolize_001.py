"""KOS-BADGE-NUDGE-TOOLIZE-001: badge-late auto-nudge in kos-pm-poll.py.

工具化 fix 方向（包内联需求；上游 fix 方向登记 badge-release-late-after-terminal-recurrence，
2026-11-30）：工人报告已终态但牌子仍「工作中」时，由系统（而非 Human）发现并提醒。

契约（红测先行，全部在临时 KOS_PM_POLL_WORK_DIR 沙箱内跑，绝不触碰真实台账/看板）：
- 检测：看板行牌子「工作中」且带 claim= 时间戳（真正开工，_is_running 口径），
  而其任务目录 <task>/reports/ 已有终态报告（mtime 晚于 claim 时刻，规避复牌
  场景误报，与 kos-board.py show 的「⚠ 该任务已有终态报告」同口径）⇒ badge-late
  发现（task id、worker、报告落盘分钟数）；
- 催办输出：默认 status pass 打印单行提醒，点名 worker、已完成任务与
  「牌子未释放，请收尾交牌」；
- 升级只走既有告警通道：同一 badge-late 持续 >30 分钟（报告 mtime 锚定，
  无状态跨轮成立）⇒ `--unacked`（文本+JSON，kos-pm-next.py 消费）注入一条
  status=BADGE-LATE 合成告警条目（#486 同款通道），≤30 分钟不进入该通道；
- `badge` 子命令：只读列出当前 badge-late 发现（--json 支持）；干净状态
  打印 count=0 且退出码 0；
- 只读红线：绝不改看板、绝不写 REPORT_ACK.json、绝不代替工人交牌
  （交牌必须工人本人收尾执行）——badge-late 全路径零文件写入。
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
TOOL = Path(os.environ.get("KOS_TEST_PM_POLL_TOOL", str(KOS / "kos-pm-poll.py")))
BOARD_TOOL_SRC = KOS / "kos-board.py"

BOARD_HEADER = (
    "# 岗位牌子（PM 登记挂「待转达」，worker claim 后翻「工作中」，"
    "收尾运行 kos-role-release.sh 改回「空闲」）\n"
    "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n|---|---|---|---|---|\n"
)
ROSTER_HEADER = "# 岗位花名册\n| 名字 | 部门 |\n|---|---|\n"


def board_row(name: str, badge: str, task: str, updated: str,
              note: str = "") -> str:
    return f"| {name} | {badge} | {task} | {updated} | {note} |\n"


class BadgeNudgeToolizeTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-badge-nudge-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        # pm-poll 读 KOS_PM_POLL_WORK_DIR；kos-board.py（import 及子进程）读 KOS_HOME。
        # 两者都指向沙箱，绝不触碰真实台账/看板。
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        os.environ["KOS_HOME"] = str(self.home)
        # 沙箱 tools/ 放真实 kos-board.py（badge 检测 import 它做权威看板解析）
        tools = self.home / "tools"
        tools.mkdir()
        shutil.copy(BOARD_TOOL_SRC, tools / "kos-board.py")
        roles = self.home / "KOS-ROLES-001"
        (roles / "roles").mkdir(parents=True)
        (roles / "roles" / "ROSTER.md").write_text(
            ROSTER_HEADER + "| Lucy | Executor（代码） |\n"
            "| Sam | Executor（记录/文档） |\n", encoding="utf-8")
        (roles / "BOARD.md").write_text(BOARD_HEADER, encoding="utf-8")
        self.board = roles / "BOARD.md"
        self.now = time.time()

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        os.environ.pop("KOS_HOME", None)
        self._tmp.cleanup()

    # --- helpers ---

    def claim_board(self, name: str = "Lucy", task: str = "KOS-DEMO-001",
                    claimed_since_s: float = 3600.0) -> None:
        """写入一行「工作中」+ claim= 时间戳（claimed_since_s 秒前领牌）。"""
        claim_dt = time.strftime("%Y-%m-%d %H:%M",
                                 time.localtime(self.now - claimed_since_s))
        with open(self.board, "a", encoding="utf-8") as fh:
            fh.write(board_row(name, "工作中", task, claim_dt,
                               f"claim={claim_dt}"))

    def put_report(self, task: str, first_line: str = "DONE",
                   age_s: float = 600.0, name: str = "code-r1.md") -> Path:
        task_dir = self.home / task
        rep_dir = task_dir / "reports"
        rep_dir.mkdir(parents=True, exist_ok=True)
        path = rep_dir / name
        path.write_text(f"{first_line}\n\nbody\n", encoding="utf-8")
        os.utime(path, (self.now - age_s, self.now - age_s))
        return path

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(TOOL), *args],
            capture_output=True, text=True, timeout=120, env=dict(os.environ))

    def run_badge_json(self) -> dict:
        proc = self.run_poll("badge", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def unacked_json(self) -> dict:
        proc = self.run_poll("--unacked", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def work_tree(self) -> set:
        out = set()
        for base, _dirs, files in os.walk(self.home):
            for f in files:
                out.add(os.path.relpath(os.path.join(base, f), self.home))
        return out

    # --- badge 子命令 ---

    def test_badge_clean_state_prints_zero_and_exits_zero(self) -> None:
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("0", proc.stdout)

    def test_badge_clean_state_json_count_zero(self) -> None:
        data = self.run_badge_json()
        self.assertEqual(data["count"], 0)
        self.assertEqual(data["badge_late"], [])

    def test_badge_lists_finding_with_task_worker_age(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE", age_s=600.0)
        data = self.run_badge_json()
        self.assertEqual(data["count"], 1)
        entry = data["badge_late"][0]
        self.assertEqual(entry["task"], "KOS-DEMO-001")
        self.assertEqual(entry["worker"], "Lucy")
        self.assertEqual(entry["status"], "DONE")
        self.assertGreaterEqual(entry["age_minutes"], 9)
        self.assertLessEqual(entry["age_minutes"], 12)

    def test_badge_text_names_worker_task_and_release_reminder(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE", age_s=600.0)
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("Lucy", proc.stdout)
        self.assertIn("KOS-DEMO-001", proc.stdout)
        self.assertIn("牌子未释放，请收尾交牌", proc.stdout)

    def test_badge_reports_latest_terminal_report(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "FAIL", age_s=1200.0,
                        name="code-r0.md")
        self.put_report("KOS-DEMO-001", "DONE", age_s=300.0, name="code-r1.md")
        data = self.run_badge_json()
        self.assertEqual(data["count"], 1)
        self.assertEqual(data["badge_late"][0]["status"], "DONE")
        self.assertEqual(data["badge_late"][0]["report"], "code-r1.md")

    # --- 检测口径 ---

    def test_no_finding_when_badge_released(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE", age_s=600.0)
        # 工人已收尾交牌：牌子翻「空闲」
        with open(self.board, encoding="utf-8") as fh:
            lines = fh.readlines()
        lines[-1] = board_row("Lucy", "空闲", "KOS-DEMO-001",
                              time.strftime("%Y-%m-%d %H:%M"))
        self.board.write_text("".join(lines), encoding="utf-8")
        self.assertEqual(self.run_badge_json()["count"], 0)

    def test_no_finding_when_report_not_terminal(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "IN-PROGRESS", age_s=600.0)
        self.assertEqual(self.run_badge_json()["count"], 0)

    def test_no_finding_when_report_older_than_claim(self) -> None:
        # 复牌场景：报告是上一轮的（早于本次 claim 时刻）→ 不催
        self.claim_board(claimed_since_s=600.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=3600.0)
        self.assertEqual(self.run_badge_json()["count"], 0)

    def test_pending_badge_not_flagged(self) -> None:
        # 待转达（已登记未开工）：不是「工作中」，不进 badge-late
        with open(self.board, "a", encoding="utf-8") as fh:
            fh.write(board_row("Lucy", "待转达", "KOS-DEMO-001",
                               time.strftime("%Y-%m-%d %H:%M")))
        self.put_report("KOS-DEMO-001", "DONE", age_s=600.0)
        self.assertEqual(self.run_badge_json()["count"], 0)

    def test_legacy_suffixed_terminal_first_line_counts(self) -> None:
        # 历史尾缀首行（DONE — 说明）按 token 分类也算终态（与 pm-poll 口径一致）
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE — with note", age_s=600.0)
        self.assertEqual(self.run_badge_json()["count"], 1)

    # --- 默认 status pass：催办单行输出 ---

    def test_status_pass_prints_nudge_line(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE", age_s=600.0)
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("Lucy", proc.stdout)
        self.assertIn("KOS-DEMO-001", proc.stdout)
        self.assertIn("牌子未释放，请收尾交牌", proc.stdout)

    def test_status_pass_clean_state_no_nudge_section(self) -> None:
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("牌子未释放", proc.stdout)
        self.assertNotIn("BADGE-LATE", proc.stdout)

    # --- 升级：>30 分钟走菜单栏告警通道（--unacked，#486 同款） ---

    def test_unacked_escalates_after_30_minutes(self) -> None:
        self.claim_board(claimed_since_s=3600.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=31 * 60)
        data = self.unacked_json()
        entries = [e for e in data["unacked"] if e.get("status") == "BADGE-LATE"]
        self.assertEqual(len(entries), 1)
        entry = entries[0]
        self.assertEqual(entry["task"], "KOS-DEMO-001")
        self.assertEqual(entry["worker"], "Lucy")
        self.assertIsInstance(entry["rel"], str)
        self.assertIsInstance(entry["sha256"], str)
        self.assertTrue(entry["badge_late"])
        self.assertGreaterEqual(entry["age_minutes"], 30)

    def test_unacked_under_30_minutes_not_escalated(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE", age_s=10 * 60)
        data = self.unacked_json()
        self.assertFalse(
            [e for e in data["unacked"] if e.get("status") == "BADGE-LATE"])

    def test_unacked_text_shows_badge_late_line(self) -> None:
        self.claim_board(claimed_since_s=3600.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=31 * 60)
        proc = self.run_poll("--unacked")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("BADGE-LATE", proc.stdout)
        self.assertIn("Lucy", proc.stdout)
        self.assertIn("KOS-DEMO-001", proc.stdout)

    def test_alert_entry_sha_stable_across_polls(self) -> None:
        # 同一 badge-late 跨轮合成条目 sha256 稳定（kos-pm-next.py 快照去重语义）
        self.claim_board(claimed_since_s=3600.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=31 * 60)
        first = self.unacked_json()
        time.sleep(1.1)
        second = self.unacked_json()
        sha1 = [e["sha256"] for e in first["unacked"]
                if e.get("status") == "BADGE-LATE"][0]
        sha2 = [e["sha256"] for e in second["unacked"]
                if e.get("status") == "BADGE-LATE"][0]
        self.assertEqual(sha1, sha2)

    # --- 只读红线 ---

    def test_badge_paths_write_nothing_to_work_dir(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE", age_s=31 * 60)
        before = self.work_tree()
        for args in (("badge",), ("badge", "--json"), ("--unacked",),
                     ("--unacked", "--json"), ()):
            proc = self.run_poll(*args)
            self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.work_tree(), before,
                         "badge-late path must be read-only: no file written")
        self.assertFalse((self.home / "REPORT_ACK.json").exists(),
                         "REPORT_ACK.json must never be touched")

    def test_board_file_content_unchanged(self) -> None:
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE", age_s=600.0)
        before = self.board.read_text(encoding="utf-8")
        self.run_poll("badge")
        self.run_poll()
        self.assertEqual(self.board.read_text(encoding="utf-8"), before)

    def test_missing_board_tool_degrades_visible_not_crash(self) -> None:
        # 沙箱无 kos-board.py（复制前删掉）⇒ 可见降级，不崩溃、不误报
        (self.home / "tools" / "kos-board.py").unlink()
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE", age_s=600.0)
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.run_badge_json()["count"], 0)


if __name__ == "__main__":
    unittest.main()
